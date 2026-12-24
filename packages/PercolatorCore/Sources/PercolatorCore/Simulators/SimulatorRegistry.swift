import Foundation
import os
import SlotsClient

/// One `xcslot sim … --json` call (ADR 0030, #1060): the daemon's only way to xcslot's simulator registry, its ensure
/// locks and its expiry; also `derived-data delete` (#1221), xcslot's other per-checkout artifacts. Never opens a file
/// under `XCSLOT_HOME`.
enum SimRegistryRequest: Sendable, Equatable {
    enum Delete: Sendable, Equatable {
        case udids([String])
        case inside(String)
        case gone
    }

    enum Expire: Sendable, Equatable {
        case none
        case udids([String])
    }

    /// Entries (all, or those `inside` a path), each with its `simctl` state, lease and expiry by `prefix`;
    /// `registryOnly`: no `simctl` (no states, nothing expired), leases still probed.
    case list(inside: String? = nil, prefix: String? = nil, registryOnly: Bool = false)
    /// The checkout's private simulator of `type` (nil = xcslot's default), named with `label`.
    case ensurePrivate(type: String?, label: String, worktree: String)
    case delete(Delete)
    /// Records booted private simulators' use; deletes the expired among `delete`; shuts down `shutdown` if unleased.
    case expire(prefix: String?, delete: Expire, shutdown: [String])
    /// Another store's entries for `inside` (the cut-over import).
    case importing(from: String, inside: [String])
    /// `xcslot derived-data delete --gone` (#1221): the DerivedData xcslot recorded for checkouts that are gone.
    case deleteGoneDerivedData
    /// `sim services` (#1322, ADR 0045): a registered simulator's off-list; `overrides` set it first (`[:]` = the built-in
    /// defaults), nil only reads it (a shut-down private one's `disabled.plist` is written either way).
    case services(udid: String, overrides: [String: Bool]?)
    /// `sim services --worktree` (#1517, ADR 0059): the off-list the checkout's new private simulators start with.
    case checkoutServices(worktree: String, overrides: [String: Bool])

    /// The whole argv after the binary.
    var command: [String] {
        if case .deleteGoneDerivedData = self { return ["derived-data", "delete", "--json", "--api", "\(SlotsAPI.current)", "--gone"] }
        return ["sim"] + arguments
    }

    /// After `sim`.
    private var arguments: [String] {
        let api = ["--json", "--api", "\(SlotsAPI.current)"]
        switch self {
        case .list(let inside, let prefix, let registryOnly):
            return ["list"] + api + (inside.map { ["--inside", $0] } ?? []) + (prefix.map { ["--prefix", $0] } ?? [])
                + (registryOnly ? ["--registry"] : [])
        case .ensurePrivate(let type, let label, let worktree):
            return ["ensure"] + api + ["--private", "--label", label, "--worktree", worktree] + (type.map { ["--type", $0] } ?? [])
        case .delete(.udids(let udids)): return ["delete"] + api + udids.flatMap { ["--udid", $0] }
        case .delete(.inside(let path)): return ["delete"] + api + ["--inside", path]
        case .delete(.gone): return ["delete"] + api + ["--gone"]
        case .expire(let prefix, let delete, let shutdown):
            var arguments = ["expire"] + api + (prefix.map { ["--prefix", $0] } ?? [])
            if case .udids(let udids) = delete { arguments += udids.flatMap { ["--delete", $0] } }
            return arguments + shutdown.flatMap { ["--shutdown", $0] }
        case .importing(let from, let inside): return ["import"] + api + ["--from", from] + inside.flatMap { ["--inside", $0] }
        case .deleteGoneDerivedData: return []
        case .services(let udid, let overrides):
            return ["services", udid] + api + (overrides.map(Self.change) ?? [])
        case .checkoutServices(let worktree, let overrides):
            return ["services", "--worktree", worktree] + api + Self.change(overrides)
        }
    }

    private static func change(_ overrides: [String: Bool]) -> [String] {
        guard !overrides.isEmpty else { return ["--defaults"] }
        let off = overrides.filter { !$0.value }.keys.sorted(), keep = overrides.filter(\.value).keys.sorted()
        return (off.isEmpty ? [] : ["--off", off.joined(separator: ",")]) + (keep.isEmpty ? [] : ["--keep", keep.joined(separator: ",")])
    }

    /// The document kind it answers with.
    var kind: String {
        switch self {
        case .list: SlotsSimList.kind
        case .ensurePrivate: SlotsSimEnsured.kind
        case .delete, .expire: SlotsSimChanges.kind
        case .importing: SlotsSimImported.kind
        case .deleteGoneDerivedData: SlotsDerivedDataChanges.kind
        case .services: SlotsSimServicesState.kind
        case .checkoutServices: SlotsSimCheckoutServices.kind
        }
    }
}

/// Runs `sim` requests. Production: the bundled `xcslot` (`XcslotSimRegistry`; none bundled = no answer). Tests: a fake.
protocol SimulatorRegistry: Sendable {
    /// The command's whole stdout; nil when it couldn't be run at all (no answer).
    func run(_ request: SimRegistryRequest, environment extra: [String: String]) async -> Data?
}

extension SimulatorRegistry {
    private static var logger: Logger { Logger(subsystem: "dev.percolator.daemon", category: "simulators") }

    /// The request's document, or why not: xcslot's own `error` document, else a `failed` one naming what went wrong.
    func call<Document: Decodable & Sendable & Equatable>(
        _ request: SimRegistryRequest, as: Document.Type = Document.self, environment extra: [String: String] = [:]
    ) async -> Result<Document, SlotsSimError> {
        guard let output = await run(request, environment: extra) else {
            return .failure(SlotsSimError(code: .failed, message: "xcslot couldn't be run"))
        }
        switch SlotsSimReply<Document>.decode(output, kind: request.kind) {
        case .value(let document): return .success(document)
        case .error(let error): return .failure(error)
        case .unsupported(let api): return .failure(SlotsSimError(code: .failed, message: "xcslot answered api \(api)"))
        case .malformed:
            Self.logger.error("unreadable xcslot \(request.kind, privacy: .public) reply")
            return .failure(SlotsSimError(code: .failed, message: "xcslot's answer was unreadable"))
        }
    }

    /// The whole registry (or `inside`); nil when it can't be read.
    func list(inside: String? = nil, prefix: String? = nil, registryOnly: Bool = false) async -> SlotsSimList? {
        try? await call(.list(inside: inside, prefix: prefix, registryOnly: registryOnly), as: SlotsSimList.self).get()
    }

    /// nil when xcslot didn't answer (nothing known to have changed).
    func changes(_ request: SimRegistryRequest) async -> SlotsSimChanges? {
        switch await call(request, as: SlotsSimChanges.self) {
        case .success(let changes):
            for failure in changes.failed {
                Self.logger.error("simulator \(failure.udid, privacy: .public): \(failure.message, privacy: .public)")
            }
            return changes
        case .failure(let error):
            Self.logger.error("xcslot sim failed: \(error.message, privacy: .public)")
            return nil
        }
    }
}

/// The bundled `xcslot` as a child per call, in the store environment (`XCSLOT_HOME` = this home's, ADR 0030).
struct XcslotSimRegistry: SimulatorRegistry {
    /// nil (no bundled `xcslot`) = no answer.
    let binary: URL?
    let environment: @Sendable () async -> [String: String]
    var runner: any CommandRunning = ProcessRunner()
    /// Past xcslot's own waits: an ensure may wait 30 s for a name, then create; a delete runs `simctl` per device.
    static let timeout = Duration.seconds(900)

    func run(_ request: SimRegistryRequest, environment extra: [String: String]) async -> Data? {
        guard let binary else { return nil }
        let environment = await environment().merging(extra) { $1 }
        do {
            let result = try await runner.run(
                binary, arguments: request.command, currentDirectory: nil, environment: environment, timeout: Self.timeout)
            return Data(result.stdout.utf8)
        } catch {
            return nil
        }
    }
}
