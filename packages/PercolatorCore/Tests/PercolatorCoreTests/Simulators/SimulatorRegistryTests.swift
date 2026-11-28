import Foundation
@testable import PercolatorCore
import Slots
import SlotsClient
import Testing

/// Core's side of `xcslot sim … --json` (#1060): the argv it sends is what xcslot parses, and a registry that can't
/// answer is "nothing known".
@Suite(.timeLimit(.minutes(1))) struct SimulatorRegistryTests {
    /// Every request parses, through xcslot's own parser, into the command it means.
    @Test func everyRequestIsWhatXcslotParses() throws {
        func parsed(_ request: SimRegistryRequest) throws -> CLICommand {
            try CLIParse.parse(["sim"] + request.arguments, environment: [:])
        }
        #expect(try parsed(.list(inside: "/w", prefix: "ptr-", registryOnly: true))
            == .simList(json: true, query: SimAPI.Query(inside: "/w", prefix: "ptr-", registryOnly: true), api: 1))
        #expect(try parsed(.ensurePrivate(type: "iPhone 17", label: "app-wt", worktree: "/w"))
            == .simEnsureJSON(SimAPI.EnsureRequest(target: .privateFor(label: "app-wt"), type: "iPhone 17", worktree: "/w"), api: 1))
        #expect(try parsed(.ensurePrivate(type: nil, label: "app-wt", worktree: "/w"))
            == .simEnsureJSON(SimAPI.EnsureRequest(target: .privateFor(label: "app-wt"), type: nil, worktree: "/w"), api: 1))
        #expect(try parsed(.delete(.udids(["A", "B"]))) == .simDelete(.udids(["A", "B"]), api: 1))
        #expect(try parsed(.delete(.inside("/w"))) == .simDelete(.inside("/w"), api: 1))
        #expect(try parsed(.delete(.gone)) == .simDelete(.gone, api: 1))
        #expect(try parsed(.expire(prefix: "ptr-", delete: .udids(["A"]), shutdown: ["B"]))
            == .simExpire(SimAPI.ExpireRequest(prefix: "ptr-", delete: .udids(["A"]), shutdown: ["B"]), api: 1))
        #expect(try parsed(.expire(prefix: nil, delete: .none, shutdown: [])) == .simExpire(SimAPI.ExpireRequest(), api: 1))
        #expect(try parsed(.importing(from: "/s/v1", inside: ["/a"])) == .simImport(from: "/s/v1", inside: ["/a"], api: 1))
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

    /// In process: the ensure answer and its error document, as the CLI prints them; a verb it doesn't serve answers nothing.
    @Test func theInProcessRegistryEnsuresAndRefusesWhatItDoesntServe() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let xcrun = temp.url.appending(path: "fake-xcrun")
        let catalog = #"{"devicetypes":[{"name":"iPhone 17","identifier":"type-17"}],"runtimes":[{"platform":"iOS","isAvailable":true,"version":"27.0","name":"iOS 27.0","identifier":"rt-27","supportedDeviceTypes":[{"identifier":"type-17"}]}],"devices":{"rt-27":[]},"pairs":{}}"#
        try FakeExecutable.install(
            "#!/bin/sh\ncase \"$2\" in list) echo '\(catalog)' ;; create) echo NEW-UDID ;; esac\nexit 0\n", at: xcrun)
        let worktree = temp.url.appending(path: "wt", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
        let environment = ["XCSLOT_HOME": temp.url.appending(path: "xcslot").path, "XCSLOT_XCRUN": xcrun.path, "XCSLOT_SIM_PREFIX": "ptr-"]
        let registry = InProcessSimRegistry(environment: { environment })
        let ensured = await registry.call(.ensurePrivate(type: "iPhone 17", label: "app", worktree: worktree.path), as: SlotsSimEnsured.self)
        #expect(ensured == .success(SlotsSimEnsured(udid: "NEW-UDID", name: "ptr-app-iPhone 17", created: true)))
        let missing = await registry.call(
            .ensurePrivate(type: "iPhone 17", label: "app", worktree: temp.url.appending(path: "typo").path), as: SlotsSimEnsured.self)
        #expect((try? missing.get()) == nil)
        #expect(InProcessSimRegistry.answer(["sim", "prune"], environment: environment) == nil)
    }
}
