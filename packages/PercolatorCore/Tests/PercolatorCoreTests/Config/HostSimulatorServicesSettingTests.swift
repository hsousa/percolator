import Foundation
import PercolatorProtocol
import SlotsClient
import Testing
@testable import PercolatorCore

/// `simulators.services.<id>` as a host setting (#1323, ADR 0045): the global layer of the service table, written through
/// `host.setSetting` and published as `HostSettings.simulatorServices` (built-in + global only).
@Suite(.timeLimit(.minutes(1))) final class HostSimulatorServicesSettingTests {
    let temp: TempDir
    let paths: PercolatorPaths
    let published = HostSettingsPublished()
    let service: HostSettingsService

    init() throws {
        temp = try TempDir()
        paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createRoot()
        let published = published
        service = HostSettingsService(
            configFile: paths.configFile, loader: ConfigLoader(paths: paths), setPoolBudget: { _, _ in }, knownPools: { [] },
            publish: { published.append($0) })
    }

    deinit { temp.remove() }

    private func configText() -> String { (try? String(contentsOf: paths.configFile, encoding: .utf8)) ?? "" }

    private func row(_ id: String, in settings: HostSettings?) -> SimulatorServicesState.Service? {
        settings?.simulatorServices?.first { $0.id == id }
    }

    @Test func theTableIsPublishedOnTheBuiltInDefaultsInTableOrder() async throws {
        let settings = await service.current()
        let rows = try #require(settings.simulatorServices)
        #expect(rows.map(\.id) == SlotsSimServices.ids)
        #expect(rows.allSatisfy { $0.source == .builtIn && $0.global == nil && $0.shared == nil && $0.notInRuntime == nil })
        let off = Set(SlotsSimServices.defaultOff)
        #expect(rows.allSatisfy { $0.running == !off.contains($0.id) })
        let siri = try #require(rows.first { $0.id == "siri" })
        #expect(!siri.effect.isEmpty && !siri.name.isEmpty)
    }

    @Test func aHostDefaultWritesTheGlobalLayerAndResetRemovesIt() async throws {
        let builtIn = try #require(row("siri", in: await service.current())).running
        try await service.set(HostSettingParams(key: HostSettingKey.simulatorService("siri"), value: .bool(!builtIn)))
        let set = try #require(row("siri", in: published.last))
        #expect(set.running == !builtIn && set.source == .global && set.global == !builtIn)
        // A subgroup nobody sets follows its group, and says the global layer decided.
        let intelligence = try #require(row("siri.intelligence", in: published.last))
        #expect(intelligence.running == !builtIn && intelligence.source == .global && intelligence.global == nil)
        #expect(ConfigLoader(paths: paths).load(repositoryRoot: nil).config.simulatorServices == ["siri": !builtIn])

        try await service.set(HostSettingParams(key: HostSettingKey.simulatorService("siri"), value: .unset))
        let reset = try #require(row("siri", in: published.last))
        #expect(reset.running == builtIn && reset.source == .builtIn && reset.global == nil)
        #expect(!configText().contains("\"siri\""))
    }

    @Test func aDottedSubgroupIDIsOneKey() async throws {
        try await service.set(HostSettingParams(key: HostSettingKey.simulatorService("health.home"), value: .bool(true)))
        #expect(ConfigLoader(paths: paths).load(repositoryRoot: nil).config.simulatorServices == ["health.home": true])
        #expect(row("health.home", in: published.last)?.global == true)
    }

    @Test func unknownIDsAndOtherValuesAreRefusedAndNothingIsWritten() async {
        let refused: [(String, HostSettingValue)] = [
            (HostSettingKey.simulatorService("nope"), .bool(true)),
            (HostSettingKey.simulatorService("siri"), .int(1)),
            (HostSettingKey.simulatorService("siri"), .string("true")),
            (HostSettingKey.simulatorService("siri"), .strings(["true"])),
            ("simulators.services.", .bool(true)),
        ]
        for (key, value) in refused {
            do {
                try await service.set(HostSettingParams(key: key, value: value))
                Issue.record("\(key) = \(value) was accepted")
            } catch {
                #expect(error.code == .invalidRequest, "\(key): \(error)")
            }
        }
        #expect(!configText().contains("simulators"))
    }
}
