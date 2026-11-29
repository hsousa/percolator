import Foundation
import PercolatorClient
import PercolatorProtocol
import SlotsClient
import Testing
@testable import PercolatorCore

/// `host.setUserShims` (#1011): installs or removes the user-level shims through `xcslot shims install|uninstall` (no
/// directory: the user's), then the probe re-reads and the settings are published.
@Suite(.timeLimit(.minutes(1))) final class UserShimsSettingTests {
    let temp: TempDir
    let control = FakeShimsControl()
    let probe: UserShimsProbe
    let published = HostSettingsPublished()
    let service: HostSettingsService

    init(withControl: Bool = true) throws {
        temp = try TempDir()
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createRoot()
        let control = control
        probe = UserShimsProbe(control: control)
        let probe = probe
        let published = published
        let probes = HostSettingsService.Probes(
            appleModelAvailable: { nil }, userShimsInstalled: { await probe.read() }, userShims: probe)
        let loader = ConfigLoader(paths: paths)
        // Without a control: the service's default (no `xcslot`).
        service = withControl
            ? HostSettingsService(
                configFile: paths.configFile, loader: loader, setPoolBudget: { _, _ in }, knownPools: { [] }, probes: probes,
                userShimsControl: { control }, publish: { published.append($0) })
            : HostSettingsService(
                configFile: paths.configFile, loader: loader, setPoolBudget: { _, _ in }, knownPools: { [] }, probes: probes,
                publish: { published.append($0) })
    }

    deinit { temp.remove() }

    private func refusal(_ installed: Bool) async -> ProtocolError? {
        do {
            try await service.setUserShims(installed: installed)
            return nil
        } catch {
            return error
        }
    }

    @Test func installingRunsTheUserInstallThenPublishesTheNewState() async {
        #expect(await refusal(true) == nil)
        #expect(control.requests.first == .installUser)
        #expect(await probe.read() == true)
        #expect(published.last?.userShimsInstalled == true)
    }

    @Test func removingRunsTheUserUninstallThenPublishesTheNewState() async {
        #expect(await refusal(true) == nil)
        #expect(await refusal(false) == nil)
        #expect(control.requests.contains(.uninstallUser))
        #expect(await probe.read() == false)
        #expect(published.last?.userShimsInstalled == false)
    }

    @Test func aFileThatIsntXcslotsIsRefusedWithXcslotsMessage() async {
        control.reply(FakeShimsControl.line(SlotsQueueError(code: .foreignFile, message: "/u/xcodebuild is not an xcslot shim")))
        let error = await refusal(true)
        #expect(error?.code == .invalidRequest)
        #expect(error?.message.contains("/u/xcodebuild is not an xcslot shim") == true)
        #expect(published.all.isEmpty || published.last?.userShimsInstalled != true)
    }

    @Test(arguments: [true, false])
    func anyOtherFailureIsAnInternalError(installed: Bool) async {
        control.reply(FakeShimsControl.line(SlotsQueueError(code: .failed, message: "disk full")))
        #expect(await refusal(installed)?.code == .internalError)
        control.reply(.some(nil))
        #expect(await refusal(installed)?.code == .internalError)
        control.reply(Data("not json".utf8))
        #expect(await refusal(installed)?.code == .internalError)
    }

    @Test func withoutXcslotItIsAnInternalError() async throws {
        let none = try UserShimsSettingTests(withControl: false)
        defer { none.temp.remove() }
        do {
            try await none.service.setUserShims(installed: true)
            Issue.record("expected a refusal")
        } catch {
            #expect(error.code == .internalError)
        }
    }
}

/// The same through a daemon with the real `xcslot`: the user's shims are written under the daemon's `HOME` and bake in
/// this daemon's store (`XCSLOT_HOME` = `<home>/xcslot`), whatever store the daemon's own environment inherited.
@Suite(.timeLimit(.minutes(1))) struct UserShimsDaemonTests {
    @Test func theShimsAreWrittenForThisDaemonsStoreAndRemovedAgain() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createRoot()
        let userHome = temp.url.appending(path: "user", directoryHint: .isDirectory)
        let shimsDirectory = userHome.appending(path: ".local/share/xcslot/shims", directoryHint: .isDirectory)
        let daemon = try await Daemon(
            paths: paths, version: "test",
            environment: { CoverageEnvironment.adding(to: ["PATH": "/usr/bin:/bin", "HOME": userHome.path, "XCSLOT_HOME": "/other/store"]) },
            terminalShell: nil, registry: ProcessGroupRegistry(), xcslotBinary: try FixtureSlotStore.binary()
        )
        try await daemon.start()
        defer { Task { await daemon.stop() } }
        let (client, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        defer { Task { await client.close() } }

        #expect(try await client.request(.hostSetUserShims(HostUserShimsParams(installed: true))) == .accepted)
        let script = try String(contentsOf: shimsDirectory.appending(path: "xcodebuild"), encoding: .utf8)
        #expect(script.contains("XCSLOT_HOME='\(paths.xcslotHome.path)'"))
        #expect(!script.contains("/other/store"))
        #expect(FileManager.default.fileExists(atPath: shimsDirectory.appending(path: "xcslot").path))

        #expect(try await client.request(.hostSetUserShims(HostUserShimsParams(installed: false))) == .accepted)
        #expect(!FileManager.default.fileExists(atPath: shimsDirectory.appending(path: "xcodebuild").path))
    }
}
