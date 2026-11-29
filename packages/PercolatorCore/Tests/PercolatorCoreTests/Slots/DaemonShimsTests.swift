import Foundation
@testable import PercolatorCore
import SlotsClient
import Synchronization
import Testing

@Suite(.timeLimit(.minutes(1))) struct DaemonShimsTests {
    struct Rig {
        let temp: TempDir
        let dir: URL
        let control = FakeShimsControl()
        let shims: DaemonShims

        init() throws {
            temp = try TempDir()
            dir = temp.url.appending(path: "home/xcslot/shims")
            shims = DaemonShims(directory: dir, control: control)
        }

        func shim(_ tool: String) -> URL { dir.appending(path: tool) }
        func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
        func on(_ environment: [String: String] = ["PATH": "/usr/bin"]) async -> [String: String] {
            await shims.apply(to: environment, enabled: true)
        }
        func off(_ environment: [String: String] = ["PATH": "/usr/bin"]) async -> [String: String] {
            await shims.apply(to: environment, enabled: false)
        }
    }

    @Test func enabledAsksXcslotToInstallAndPutsDirectoryFirst() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let env = await rig.on(["PATH": "/usr/bin:/bin", "HOME": "/h"])
        #expect(env["PATH"] == rig.dir.path + ":/usr/bin:/bin")
        #expect(env["HOME"] == "/h")
        #expect(env["PERCOLATOR_SHIMS_DIR"] == rig.dir.path)
        #expect(rig.control.requests == [.install(directory: rig.dir)])
    }

    @Test func unchangedShimsAreNotInstalledAgain() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        _ = await rig.on()
        #expect(await rig.on()["PATH"] == rig.dir.path + ":/usr/bin")
        #expect(rig.control.requests.count == 1)
    }

    @Test(arguments: [true, false])
    func aRemovedOrReplacedShimIsAskedForAgain(removed: Bool) async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        _ = await rig.on()
        try FileManager.default.removeItem(at: rig.shim("swift"))
        if !removed { try Data("mine".utf8).write(to: rig.shim("swift")) }
        let env = await rig.on()
        #expect(rig.control.requests.count == 2)
        // A foreign file in its place: unshimmed.
        #expect(env["PATH"] == (removed ? rig.dir.path + ":/usr/bin" : "/usr/bin"))
    }

    /// A chmod changes no mtime, inode or size: the mode counts too, or a shim PATH lookup skips is never repaired.
    @Test func aShimThatLostItsModeIsAskedForAgain() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        rig.control.writeOwnFiles()
        _ = await rig.on()
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: rig.shim("swift").path)
        _ = await rig.on()
        #expect(rig.control.requests.count == 2)
    }

    @Test func anUninstallThatLeavesForeignFilesIsNotRepeatedUntilTheyChange() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        _ = await rig.on()
        try Data("mine".utf8).write(to: rig.dir.appending(path: "keep"))
        _ = await rig.off()
        _ = await rig.off()
        #expect(rig.control.requests.count == 2)
        try Data("more".utf8).write(to: rig.dir.appending(path: "keep-too"))
        _ = await rig.off()
        #expect(rig.control.requests.count == 3)
    }

    @Test func aFailedUninstallIsAskedAgain() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        _ = await rig.on()
        rig.control.reply(.some(nil))
        #expect(await rig.off() == ["PATH": "/usr/bin"])
        rig.control.reply(nil)
        _ = await rig.off()
        #expect(rig.control.requests.count == 3)
        #expect(!rig.exists(rig.dir))
    }

    @Test func turningOffDuringAnInstallThatLeftNothingAsksNothingMore() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        rig.control.hold()
        rig.control.reply(.some(nil))
        let on = Task { await rig.on() }
        #expect(await waitFor { rig.control.requests.count == 1 })
        let off = Task { await rig.off() }
        #expect(await staysFalse(for: .milliseconds(100)) { rig.control.requests.count > 1 })
        rig.control.release()
        _ = await on.value
        #expect(await off.value == ["PATH": "/usr/bin"])
        #expect(rig.control.requests == [.install(directory: rig.dir)])
    }

    /// What startup and a hello read (`knownBase`): never waits for `xcslot`.
    @Test func theNonWaitingFormAnswersAtOnceAndInstallsBehind() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        rig.control.hold()
        let first = await rig.shims.applyKnown(to: ["PATH": "/usr/bin"], enabled: true)
        #expect(first == ["PATH": "/usr/bin"], "nothing installed yet")
        #expect(await waitFor { rig.control.requests.count == 1 })
        #expect(await rig.shims.applyKnown(to: ["PATH": "/usr/bin"], enabled: true) == ["PATH": "/usr/bin"])
        rig.control.release()
        #expect(await waitFor {
            await rig.shims.applyKnown(to: ["PATH": "/usr/bin"], enabled: true)["PATH"] == rig.dir.path + ":/usr/bin"
        })
        #expect(rig.control.requests.count == 1)
        // Turned off: unshimmed at once, uninstalled behind.
        #expect(await rig.shims.applyKnown(to: ["PATH": "/usr/bin"], enabled: false) == ["PATH": "/usr/bin"])
        #expect(await waitFor { !rig.exists(rig.dir) })
    }

    @Test func existingOccurrenceMovesToFrontWithoutDuplicate() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let env = await rig.on(["PATH": "/opt/bin:\(rig.dir.path):/usr/bin:\(rig.dir.path)"])
        #expect(env["PATH"] == "\(rig.dir.path):/opt/bin:/usr/bin")
    }

    @Test func missingPathGetsSystemDefaults() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        #expect(await rig.on([:])["PATH"] == rig.dir.path + ":/usr/bin:/bin:/usr/sbin:/sbin")
    }

    @Test func disabledAfterEnabledUninstallsAndLeavesPath() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        _ = await rig.on()
        #expect(await rig.off() == ["PATH": "/usr/bin"])
        #expect(!rig.exists(rig.dir))
        #expect(rig.control.requests == [.install(directory: rig.dir), .uninstall(directory: rig.dir)])
        // Nothing left: nothing to ask.
        _ = await rig.off()
        #expect(rig.control.requests.count == 2)
        // Back on installs again.
        #expect(await rig.on()["PATH"] == rig.dir.path + ":/usr/bin")
        #expect(rig.control.requests.count == 3)
    }

    @Test func noXcslotLeavesThePathAndTouchesNothing() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        _ = await rig.on()
        let without = DaemonShims(directory: rig.dir, control: nil)
        for enabled in [true, false] {
            #expect(await without.apply(to: ["PATH": "/usr/bin"], enabled: enabled) == ["PATH": "/usr/bin"])
        }
        #expect(rig.exists(rig.shim("swift")))
    }

    @Test func foreignFileLeavesPathAndFileUntouched() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try FileManager.default.createDirectory(at: rig.dir, withIntermediateDirectories: true)
        let foreign = Data("#!/bin/sh\necho mine\n".utf8)
        try foreign.write(to: rig.shim("swift"))
        #expect(await rig.on() == ["PATH": "/usr/bin"])
        // Still refused on the next launch, without asking again while nothing changed.
        #expect(await rig.on() == ["PATH": "/usr/bin"])
        #expect(rig.control.requests.count == 1)
        _ = await rig.off()
        #expect(try Data(contentsOf: rig.shim("swift")) == foreign)
        // Gone: the next launch installs.
        try FileManager.default.removeItem(at: rig.shim("swift"))
        #expect(await rig.on()["PATH"] == rig.dir.path + ":/usr/bin")
    }

    @Test(arguments: [
        nil, "", "garbage", #"{"api":2,"kind":"shims","directory":"/s","shims":[]}"#, #"{"api":1,"kind":"shimsRemoved"}"#,
        #"{"api":1,"kind":"error","code":"failed","message":"no"}"#, #"{"api":1,"kind":"shims","directory":"/s","shims":[]}"#,
    ])
    func anUnusableAnswerLeavesTheEnvironmentUnshimmedAndIsAskedAgain(answer: String?) async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        rig.control.reply(.some(answer.map { Data($0.utf8) }))
        let stale = ["PATH": "/usr/bin", "ZDOTDIR": rig.shims.zshDirectory.path, "PERCOLATOR_SHIMS_DIR": "/x"]
        #expect(await rig.on(stale) == ["PATH": "/usr/bin"])
        rig.control.reply(nil)
        #expect(await rig.on()["PATH"] == rig.dir.path + ":/usr/bin")
        #expect(rig.control.requests.count == 2)
    }

    @Test func concurrentAppliesShareOneInstall() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        rig.control.hold()
        let applies = (0..<16).map { _ in Task { await rig.on()["PATH"] } }
        #expect(await waitFor { rig.control.requests.count == 1 })
        #expect(await staysFalse(for: .milliseconds(100)) { rig.control.requests.count > 1 })
        rig.control.release()
        for apply in applies { #expect(await apply.value == rig.dir.path + ":/usr/bin") }
        #expect(rig.control.requests.count == 1)
    }

    @Test func turningOffDuringAnInstallWaitsForItThenUninstalls() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        rig.control.hold()
        let on = Task { await rig.on() }
        #expect(await waitFor { rig.control.requests.count == 1 })
        let off = Task { await rig.off() }
        #expect(await staysFalse(for: .milliseconds(100)) { rig.control.requests.count > 1 })
        rig.control.release()
        _ = await on.value
        #expect(await off.value == ["PATH": "/usr/bin"])
        #expect(rig.control.requests == [.install(directory: rig.dir), .uninstall(directory: rig.dir)])
        #expect(!rig.exists(rig.dir))
    }
}

/// `XcslotShimsControl`: the command line, and reading `shims status` for `HostSettings.userShimsInstalled`.
@Suite(.timeLimit(.minutes(1))) struct XcslotShimsControlTests {
    final class Runner: CommandRunning {
        struct Refused: Error {}
        let stdout: String?
        private let seen = Mutex<[(arguments: [String], environment: [String: String]?)]>([])
        var calls: [(arguments: [String], environment: [String: String]?)] { seen.withLock { $0 } }

        init(stdout: String?) { self.stdout = stdout }

        func run(
            _ executable: URL, arguments: [String], currentDirectory: URL?, environment: [String: String]?, timeout: Duration?
        ) async throws -> CommandResult {
            seen.withLock { $0.append((arguments, environment)) }
            guard let stdout else { throw Refused() }
            return CommandResult(status: stdout.contains("error") ? 1 : 0, stdout: stdout, stderr: "why")
        }
    }

    private func control(_ runner: Runner) -> XcslotShimsControl {
        XcslotShimsControl(binary: URL(filePath: "/x/xcslot"), runner: runner, environment: ["HOME": "/h"])
    }

    @Test func requestsAreTheJSONCommandsInTheDaemonsEnvironment() async {
        let runner = Runner(stdout: "{}")
        let directory = URL(filePath: "/p/shims")
        for request in [ShimsRequest.install(directory: directory), .uninstall(directory: directory), .userStatus] {
            #expect(await control(runner).run(request) == Data("{}".utf8))
        }
        #expect(runner.calls.map(\.arguments) == [
            ["shims", "install", "/p/shims", "--json", "--api", "1"], ["shims", "uninstall", "/p/shims", "--json", "--api", "1"],
            ["shims", "status", "--json", "--api", "1"],
        ])
        #expect(runner.calls.allSatisfy { $0.environment == ["HOME": "/h"] })
    }

    @Test func theUserRequestsTakeNoDirectoryAndRunInTheGivenEnvironment() async {
        let runner = Runner(stdout: "{}")
        let environment = ["HOME": "/h", "XCSLOT_HOME": "/home/xcslot", "XCSLOT_SIM_PREFIX": "ptr-"]
        let control = XcslotShimsControl(binary: URL(filePath: "/x/xcslot"), runner: runner, environment: environment)
        for request in [ShimsRequest.installUser, .uninstallUser] { _ = await control.run(request) }
        #expect(runner.calls.map(\.arguments) == [
            ["shims", "install", "--json", "--api", "1"], ["shims", "uninstall", "--json", "--api", "1"],
        ])
        #expect(runner.calls.allSatisfy { $0.environment == environment })
    }

    @Test func aCommandThatCantRunHasNoAnswerAndAFailedOneKeepsItsDocument() async {
        #expect(await control(Runner(stdout: nil)).run(.userStatus) == nil)
        let error = #"{"api":1,"kind":"error"}"#
        #expect(await control(Runner(stdout: error)).run(.userStatus) == Data(error.utf8))
    }

    @Test(arguments: [
        (#"{"api":1,"kind":"shimsStatus","directory":"/u","installed":true}"#, true),
        (#"{"api":1,"kind":"shimsStatus","directory":"/u","installed":false}"#, false),
        (#"{"api":1,"kind":"error","code":"failed","message":"m"}"#, nil), (#"{"api":2,"kind":"shimsStatus","installed":true}"#, nil),
        ("", nil), (nil, nil),
    ] as [(String?, Bool?)])
    func userShimsInstalledReadsTheStatus(stdout: String?, installed: Bool?) async {
        #expect(await XcslotShimsControl.userShimsInstalled(control(Runner(stdout: stdout))) == installed)
    }

    @Test func userShimsAreUnknownWithoutXcslot() async {
        #expect(await XcslotShimsControl.userShimsInstalled(nil) == nil)
    }
}

/// `UserShimsProbe`: `HostSettings.userShimsInstalled` without waiting for `xcslot`.
@Suite(.timeLimit(.minutes(1))) struct UserShimsProbeTests {
    @Test func answersTheLastReadAndReportsAChangeOnce() async throws {
        let control = FakeShimsControl()
        control.hold()
        let probe = UserShimsProbe(control: control)
        let changes = Mutex(0)
        await probe.onChange { changes.withLock { $0 += 1 } }
        #expect(await probe.read() == nil, "never waits")
        #expect(await probe.read() == nil)
        #expect(await waitFor { control.requests.count == 1 })
        #expect(await staysFalse(for: .milliseconds(50)) { control.requests.count > 1 }, "one read at a time")
        control.release()
        #expect(await waitFor { changes.withLock { $0 } == 1 })
        #expect(await probe.read() == false)
        #expect(await waitFor { control.requests.count == 2 })
        #expect(await staysFalse(for: .milliseconds(50)) { changes.withLock { $0 } > 1 }, "the same answer is no change")
    }

    @Test func staysUnknownWithoutXcslot() async {
        let probe = UserShimsProbe(control: nil)
        #expect(await probe.read() == nil)
    }
}
