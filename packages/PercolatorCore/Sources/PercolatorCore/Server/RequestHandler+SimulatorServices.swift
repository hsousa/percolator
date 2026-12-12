import Foundation
import PercolatorProtocol
import SlotsClient

/// `simulator.services` (#1322, ADR 0045): the session's checkout's slimmed services; `set`/`unset` first write
/// `simulators.services` in that checkout's `.percolator.json` (`ConfigFileEditor`, no prompt: not trust-gated), then its
/// private simulators follow (`SimulatorServicesSync`). Only the session's own checkout: the daemon gate checks the session.
/// `project.simulatorServices` (#1323, Settings): the same for the project's root checkout; person only (tools denied).
extension RequestHandler {
    func simulatorServicesState(_ params: SimulatorServicesParams) async throws -> SimulatorServicesState {
        guard let session = await store.session(params.sessionID), session.status != .archived,
              let project = await store.project(session.projectID) else {
            throw ProtocolError(code: .notFound, message: "No such session")
        }
        let worktree = CheckoutEnvironment.checkout(session: session, project: project).worktree
        return try await simulatorServicesState(worktree: worktree, project: project, set: params.set ?? [:], unset: params.unset ?? [])
    }

    func projectSimulatorServicesState(_ params: ProjectSimulatorServicesParams) async throws -> SimulatorServicesState {
        guard let project = await store.project(params.projectID) else { throw ProtocolError(code: .notFound, message: "No such project") }
        return try await simulatorServicesState(worktree: project.path, project: project, set: params.set ?? [:], unset: params.unset ?? [])
    }

    private func simulatorServicesState(
        worktree: String, project: Project, set: [String: Bool], unset: [String]
    ) async throws -> SimulatorServicesState {
        guard let simulatorServices else { throw ProtocolError(code: .simulatorUnavailable, message: "Simulators aren't available") }
        try Self.validateServiceChange(set: set, unset: unset)
        let root = URL(fileURLWithPath: worktree, isDirectory: true)
        let loader = manager.configs.loader
        let layersRoot = project.isGitRepository ? root : nil
        let before = await BlockingIO.runToCompletion { SimulatorServiceSettings(layers: loader.readLayers(repositoryRoot: layersRoot)) }
        var written: String?
        if !set.isEmpty || !unset.isEmpty {
            guard project.isGitRepository else {
                throw ProtocolError(code: .invalidRequest, message: "\(project.name) isn't a git repository, so it has no \(ConfigLoader.repositoryFileName)")
            }
            let file = root.appending(path: ConfigLoader.repositoryFileName)
            let edits = set.sorted { $0.key < $1.key }.map { (keyPath: ["simulators", "services", $0.key], value: ConfigFileEditor.JSONValue?.some(.bool($0.value))) }
                + unset.sorted().map { (keyPath: ["simulators", "services", $0], value: ConfigFileEditor.JSONValue?.none) }
            let failure = await BlockingIO.runToCompletion { () -> ProtocolError? in
                do throws(ConfigFileEditor.EditError) {
                    try ConfigFileEditor.apply(file: file, edits: edits)
                } catch { return SessionManager.protocolError(error, file: file) }
                return nil
            }
            if let failure { throw failure }
            written = file.path
        }
        let after = await BlockingIO.runToCompletion { SimulatorServiceSettings(layers: loader.readLayers(repositoryRoot: layersRoot)) }
        let devices = await simulatorServices.sync(worktree: worktree, settings: after)
        let off = after.off
        let suggestions = await BlockingIO.runToCompletion { SimulatorEntitlementScan.suggestions(checkout: root, off: off) }
        return SimulatorServicesState(
            services: after.services(drift: devices.lazy.compactMap(\.unknownLabels).first),
            suggestions: suggestions,
            devices: devices.map {
                SimulatorServicesState.Device(
                    udid: $0.udid, name: $0.name, booted: $0.booted, rebootPending: $0.rebootPending, started: $0.started,
                    startsAtNextBoot: $0.startsAtNextBoot)
            },
            changed: SimulatorServiceSettings.changed(from: before.off, to: off), written: written)
    }

    /// Known ids only, none both set and unset.
    static func validateServiceChange(set: [String: Bool], unset: [String]) throws(ProtocolError) {
        if let unknown = (Array(set.keys) + unset).sorted().first(where: { !SlotsSimServices.isKnown($0) }) {
            throw ProtocolError(
                code: .invalidRequest,
                message: "\(unknown) isn't a simulator service id (\(SlotsSimServices.ids.joined(separator: ", ")))")
        }
        if let both = unset.sorted().first(where: { set[$0] != nil }) {
            throw ProtocolError(code: .invalidRequest, message: "\(both) is both set and unset")
        }
    }
}
