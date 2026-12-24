import Foundation
import PercolatorProtocol

/// The agents' panel requests (#1426): `panel.list` and `panel.check`. A check is one run of the program outside any tab:
/// it touches no view, schedules nothing and never runs a verb (a printed `then` is only returned). A project panel the
/// person hasn't approved at its folder's current hash never runs here either. A check asking for a `screenshot` gets a
/// connected Mac app's picture of a good run's tree (`PanelRenderers`, #1427), or why there is none.
extension PanelService {
    /// Every panel the session's scope offers, by name.
    func list(_ sessionID: SessionID) async throws -> [PanelInfo] {
        let (_, project, checkout) = try await place(sessionID)
        let catalog = catalog
        let found = await BlockingIO.runToCompletion { () -> [(PanelDefinition, String?)] in
            catalog.definitions(checkout: checkout).values.map { definition in
                (definition, definition.source == .project ? try? PanelFolderHash.hash(of: definition.folder) : nil)
            }
        }
        return found.map { definition, hash in
            var info = PanelInfo(name: definition.name, source: PanelInfo.Source(rawValue: definition.source.rawValue), folder: definition.folder.path)
            switch definition.manifest {
            case .success(let manifest):
                info.title = manifest.title
                info.symbol = manifest.symbol
                describeProps(of: manifest, named: definition.name, in: PanelScope(definition, in: project.id), project: project, on: &info)
                info.capabilities = manifest.capabilities
                info.refresh = Self.refreshInfo(of: manifest)
            case .failure(let error):
                info.error = error.message
            }
            // An unreadable folder can't be approved either.
            info.needsApproval = definition.source == .project && (hash == nil || project.trustedPanels?[definition.name] != hash)
            return info
        }
        .sorted { $0.name < $1.name }
    }

    /// One run of the session's panel `params.panel` with the given event (default `open`), state and props.
    func check(_ params: PanelCheckParams) async throws -> PanelCheckResult {
        let event = params.event ?? .object(["kind": .string("open")])
        guard case .object(let fields) = event, case .string? = fields["kind"] else {
            throw ProtocolError(code: .invalidRequest, message: "A panel event is an object with a string kind")
        }
        let (session, project, checkout) = try await place(params.sessionID)
        let catalog = catalog
        let name = params.panel
        let lookup = await BlockingIO.runToCompletion { () -> (PanelDefinition?, String?) in
            guard let definition = catalog.definition(named: name, checkout: checkout) else { return (nil, nil) }
            guard definition.source == .project else { return (definition, nil) }
            return (definition, try? PanelFolderHash.hash(of: definition.folder))
        }
        guard let definition = lookup.0 else { throw Self.notFound(name) }
        let manifest: PanelManifest
        switch definition.manifest {
        case .success(let parsed):
            manifest = parsed
        case .failure(let error):
            return PanelCheckResult(error: PanelRunError(message: error.message, at: now()), problem: error.isNewerAPI ? .needsNewer : nil)
        }
        if definition.source == .project {
            guard let hash = lookup.1 else {
                return PanelCheckResult(error: PanelRunError(message: "Couldn't read the panel's folder", at: now()))
            }
            let approved = project.trustedPanels?[definition.name]
            guard approved == hash else {
                return PanelCheckResult(
                    approval: PanelApproval(
                        panel: definition.name, path: definition.folder.path, hash: hash, changed: approved != nil, capabilities: manifest.capabilities))
            }
        }
        let context = await context(manifest: manifest, session: session, project: project, checkout: checkout)
        let runner = runner
        // Checked after the awaits above: `stop()` may have run during them, and it waits only for the checks it holds.
        guard !stopped else { throw ProtocolError(code: .unsupported, message: "Percolator is stopping") }
        let started = Self.instant(clock)
        let id = UUID()
        let scope = PanelScope(definition, in: project.id)
        let saved = savedProps(for: definition.name, in: scope, of: project)
        let run = Task { [state = params.state, props = params.props] in
            try await runner.run(definition, manifest: manifest, event: event, state: state, saved: saved, props: props, context: context)
        }
        checks[id] = run
        let result = await withTaskCancellationHandler { await run.result } onCancel: { run.cancel() }
        checks[id] = nil
        if case .failure(let error) = result, error is CancellationError { throw CancellationError() }
        let milliseconds = Self.milliseconds(since: started, on: clock)
        // A check is the panel's newest run too (#1429).
        switch result {
        case .success(let output):
            let warnings = PanelTreeCheck.capabilityWarnings(output.tree, manifest: manifest)
            let noted = warnings.isEmpty ? nil : warnings
            recordRun(definition.name, scope: scope, PanelLastRun(at: now(), milliseconds: milliseconds, stderr: output.stderr, warnings: noted))
            var checked = PanelCheckResult(tree: output.tree, stderr: output.stderr, milliseconds: milliseconds, warnings: noted)
            if let screenshot = params.screenshot {
                // A missing picture never fails the check (ADR 0052): the tree stands, with why there is no picture.
                switch await renderers.picture(of: output.tree, state: params.state, request: screenshot) {
                case .success(let png): checked.picture = png
                case .failure(let problem): checked.pictureProblem = problem.message
                }
            }
            return checked
        case .failure(let failure as PanelRunFailure):
            let error = Self.runError(failure, at: now())
            recordRun(definition.name, scope: scope, PanelLastRun(at: error.at, milliseconds: milliseconds, error: error, stderr: failure.stderr))
            return PanelCheckResult(error: error, stderr: failure.stderr, milliseconds: milliseconds)
        case .failure(let error):
            let failed = PanelRunError(message: error.localizedDescription, at: now())
            recordRun(definition.name, scope: scope, PanelLastRun(at: failed.at, milliseconds: milliseconds, error: failed))
            return PanelCheckResult(error: failed, milliseconds: milliseconds)
        }
    }

    /// The clock's now, type-erased so `milliseconds(since:on:)` can subtract it.
    static func instant(_ clock: any Clock<Duration>) -> any Sendable {
        func now<C: Clock<Duration>>(_ clock: C) -> any Sendable { clock.now }
        return now(clock)
    }

    static func milliseconds(since start: any Sendable, on clock: any Clock<Duration>) -> Int {
        func elapsed<C: Clock<Duration>>(_ clock: C) -> Duration {
            guard let start = start as? C.Instant else { return .zero }
            return start.duration(to: clock.now)
        }
        let duration = elapsed(clock)
        return Int(duration.components.seconds * 1000 + duration.components.attoseconds / 1_000_000_000_000_000)
    }
}
