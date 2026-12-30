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
        let (definition, manifest): (PanelDefinition, PanelManifest)
        switch try await ready(params.panel, project: project, checkout: checkout) {
        case .run(let found, let parsed): (definition, manifest) = (found, parsed)
        case .refused(let refusal): return PanelCheckResult(error: refusal.error, approval: refusal.approval, problem: refusal.problem)
        }
        let context = await context(manifest: manifest, session: session, project: project, checkout: checkout)
        if fields["kind"] == .string(Self.choicesEvent) {
            return try await checkChoices(params, event: event, definition: definition, manifest: manifest, project: project, context: context)
        }
        if fields["kind"] == .string(Self.imageEvent) {
            return try await checkImage(params, event: event, definition: definition, manifest: manifest, project: project, context: context)
        }
        let runner = runner
        let started = Self.instant(clock)
        let scope = PanelScope(definition, in: project.id)
        let saved = savedProps(for: definition.name, in: scope, of: project)
        let result = try await outsideTabs { [state = params.state, props = params.props] in
            try await runner.run(definition, manifest: manifest, event: event, state: state, saved: saved, props: props, context: context)
        }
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

    /// A check's `choices` event (#1569): the prop's choices as `panel.choices` gets them, over the values in force.
    private func checkChoices(
        _ params: PanelCheckParams, event: JSONValue, definition: PanelDefinition, manifest: PanelManifest, project: Project, context: PanelContext
    ) async throws -> PanelCheckResult {
        try Self.requireChoices(event["prop"]?.stringValue ?? "", in: manifest, of: definition.name)
        let props = manifest.props(saved: savedProps(for: definition.name, in: PanelScope(definition, in: project.id), of: project), own: params.props)
        let runner = runner
        let started = Self.instant(clock)
        let result = try await outsideTabs { [state = params.state] in
            try await runner.choices(definition, manifest: manifest, event: event, state: state, props: props, context: context)
        }
        let milliseconds = Self.milliseconds(since: started, on: clock)
        switch result {
        case .success(let output): return PanelCheckResult(stderr: output.stderr, milliseconds: milliseconds, options: output.options)
        case .failure(let failure):
            let error = runError(of: failure)
            return PanelCheckResult(error: error, stderr: error.stderr, milliseconds: milliseconds)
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
