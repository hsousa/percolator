import Foundation
@testable import PercolatorCore
import SlotsClient
import Testing

/// Core's side of `xcslot sim … --json` (#1060): the argv it sends is what xcslot parses, and a registry that can't
/// answer is "nothing known".
@Suite(.timeLimit(.minutes(1))) struct SimulatorRegistryTests {
    /// Every request is one this build's `xcslot` answers with a document (a usage error prints none).
    @Test func theBundledXcslotAnswersEveryRequest() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let registry = try fakeRegistry(temp)
        let path = temp.url.path
        for request: SimRegistryRequest in [
            .list(inside: path, prefix: "ptr-", registryOnly: true), .ensurePrivate(type: nil, label: "app-wt", worktree: path),
            .ensurePrivate(type: "iPhone 17", label: "app-wt", worktree: path), .delete(.udids(["A", "B"])), .delete(.inside(path)),
            .delete(.gone), .expire(prefix: "ptr-", delete: .udids(["A"]), shutdown: ["B"]), .expire(prefix: nil, delete: .none, shutdown: []),
            .importing(from: path + "/s/v1", inside: [path]), .deleteGoneDerivedData,
        ] {
            let output = try #require(await registry.run(request, environment: [:]))
            let text = String(decoding: output, as: UTF8.self)
            #expect(text.contains(#""api":1,"#), "\(request)")
            #expect(text.contains("\"kind\":\"\(request.kind)\""), "\(request): \(text)")
        }
    }

    /// The bundled `xcslot` on a temp store, its `simctl` a fake with one device type and runtime.
    private func fakeRegistry(_ temp: TempDir) throws -> XcslotSimRegistry {
        let xcrun = temp.url.appending(path: "fake-xcrun")
        let catalog = #"{"devicetypes":[{"name":"iPhone 17","identifier":"type-17"}],"runtimes":[{"platform":"iOS","isAvailable":true,"version":"27.0","name":"iOS 27.0","identifier":"rt-27","supportedDeviceTypes":[{"identifier":"type-17"}]}],"devices":{"rt-27":[]},"pairs":{}}"#
        try FakeExecutable.install(
            "#!/bin/sh\ncase \"$2\" in list) echo '\(catalog)' ;; create) echo NEW-UDID ;; esac\nexit 0\n", at: xcrun)
        let environment = FixtureSlotStore(home: temp.url.appending(path: "xcslot"))
            .environment(["XCSLOT_XCRUN": xcrun.path, "XCSLOT_SIM_PREFIX": "ptr-"])
        return XcslotSimRegistry(binary: try FixtureSlotStore.binary(), environment: { environment })
    }

    struct Unrunnable: CommandRunning {
        struct Failed: Error {}
        func run(
            _ executable: URL, arguments: [String], currentDirectory: URL?, environment: [String: String]?, timeout: Duration?
        ) async throws -> CommandResult { throw Failed() }

        func run(
            _ executable: URL, arguments: [String], currentDirectory: URL?, environment: [String: String]?, timeout: Duration?,
            input: Data?
        ) async throws -> CommandResult { throw Failed() }
    }

    @Test func anXcslotThatCannotBeRunAnswersNothing() async {
        let registry = XcslotSimRegistry(binary: URL(fileURLWithPath: "/x/xcslot"), environment: { [:] }, runner: Unrunnable())
        #expect(await registry.run(.delete(.gone), environment: [:]) == nil)
        #expect(await registry.list() == nil)
        #expect(await registry.call(.delete(.gone), as: SlotsSimChanges.self)
            == .failure(SlotsSimError(code: .failed, message: "xcslot couldn't be run")))
    }

    @Test func theBundledXcslotEnsuresAndRefusesAMissingCheckout() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let registry = try fakeRegistry(temp)
        let worktree = temp.url.appending(path: "wt", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
        let ensured = await registry.call(.ensurePrivate(type: "iPhone 17", label: "app", worktree: worktree.path), as: SlotsSimEnsured.self)
        #expect(ensured == .success(SlotsSimEnsured(udid: "NEW-UDID", name: "ptr-app-iPhone 17", created: true)))
        let missing = await registry.call(
            .ensurePrivate(type: "iPhone 17", label: "app", worktree: temp.url.appending(path: "typo").path), as: SlotsSimEnsured.self)
        #expect((try? missing.get()) == nil)
    }

    /// `sim services` (#1322): a read, an override set and `--defaults` are argv the bundled xcslot parses and stores.
    @Test func theBundledXcslotStoresAndResetsAPrivateSimulatorsServices() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let registry = try fakeRegistry(temp)
        let worktree = temp.url.appending(path: "wt", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
        _ = try await registry.call(.ensurePrivate(type: "iPhone 17", label: "app", worktree: worktree.path), as: SlotsSimEnsured.self).get()

        let read = try await registry.call(.services(udid: "NEW-UDID", overrides: nil), as: SlotsSimServicesState.self).get()
        #expect(read.isDefault && read.slimmed && read.off == SlotsSimServices.defaultOff)
        let overrides = ["icloud": true, "safari": false, "siri": true]
        let set = try await registry.call(.services(udid: "NEW-UDID", overrides: overrides), as: SlotsSimServicesState.self).get()
        #expect(!set.isDefault && set.off == SlotsSimServices.offList(overrides: overrides))
        let reset = try await registry.call(.services(udid: "NEW-UDID", overrides: [:]), as: SlotsSimServicesState.self).get()
        #expect(reset.isDefault && reset.off == SlotsSimServices.defaultOff)
    }

    @Test func withoutAnXcslotNothingIsKnown() async {
        let registry = XcslotSimRegistry(binary: nil, environment: { [:] })
        #expect(await registry.run(.delete(.gone), environment: [:]) == nil)
        #expect(await registry.list() == nil)
    }
}
