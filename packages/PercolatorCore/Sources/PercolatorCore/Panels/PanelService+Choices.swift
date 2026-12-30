import Foundation
import PercolatorProtocol

/// Runs outside any tab: `panel.check` (#1426) and `panel.choices` (#1569). They share the lookup, THE trust gate (`ready`) and
/// `outsideTabs`, which `stop()` ends.
extension PanelService {
    static let choicesEvent = "choices"

    /// A run outside any tab, as `stop()` ends it.
    struct OutsideRun: Sendable {
        var question: Question?
        let cancel: @Sendable () -> Void
        let ended: @Sendable () async -> Void
    }

    /// What a settings form asks: a newer question of the same form and prop ends the older one's run.
    struct Question: Sendable {
        var ask: PanelChoicesAsk
        var prop: String
    }

    /// Whether a panel can run outside a tab, or why it doesn't.
    enum Readiness: Sendable {
        case run(PanelDefinition, PanelManifest)
        case refused(Refusal)
    }

    struct Refusal: Sendable {
        var error: PanelRunError?
        var approval: PanelApproval?
        var problem: PanelProblem?
    }

    /// `panel.choices`: one run of the panel in force with the `choices` event for `params.prop` and the form's values. It
    /// touches no view and no last run; a project panel the person hasn't approved at its folder's hash answers its approval.
    func choices(_ params: PanelChoicesParams) async throws -> PanelChoices {
        let session: Session?
        let project: Project?
        let checkout: URL?
        switch (params.sessionID, params.projectID) {
        case (let sessionID?, nil):
            (session, project, checkout) = try await place(sessionID)
        case (nil, let projectID?):
            guard let found = await store.project(projectID) else { throw ProtocolError(code: .notFound, message: "No such project \(projectID)") }
            (session, project, checkout) = (nil, found, Self.rootCheckout(of: found))
        case (nil, nil):
            (session, project, checkout) = (nil, nil, nil)
        default:
            throw ProtocolError(code: .invalidRequest, message: "Ask for the choices of a panel of one session or one project")
        }
        let (definition, manifest): (PanelDefinition, PanelManifest)
        switch try await ready(params.panel, project: project, checkout: checkout) {
        case .run(let found, let parsed): (definition, manifest) = (found, parsed)
        case .refused(let refusal): return PanelChoices(error: refusal.error, approval: refusal.approval)
        }
        try Self.requireChoices(params.prop, in: manifest, of: definition.name)
        let context = await context(
            manifest: manifest, session: session, project: project, checkout: checkout ?? FileManager.default.homeDirectoryForCurrentUser)
        let event: JSONValue = .object(["kind": .string(Self.choicesEvent), "prop": .string(params.prop)])
        // The form's values stand for the saved ones: one that doesn't fit its prop, or is of no prop, is ignored like those.
        let props = manifest.props(saved: [params.values ?? [:]], own: nil)
        let runner = runner
        let result = try await outsideTabs(params.ask.map { Question(ask: $0, prop: params.prop) }) {
            try await runner.choices(definition, manifest: manifest, event: event, props: props, context: context)
        }
        switch result {
        case .success(let output): return PanelChoices(options: output.options)
        case .failure(let failure): return PanelChoices(error: runError(of: failure))
        }
    }

    static func requireChoices(_ prop: String, in manifest: PanelManifest, of panel: String) throws {
        guard manifest.props?.first(where: { $0.name == prop })?.choices != nil else {
            throw ProtocolError(code: .invalidRequest, message: "\(panel) has no prop \"\(prop)\" with choices")
        }
    }

    /// The panel `name` in force in `checkout` (nil: on the host), with its manifest. A project panel runs only while its
    /// folder's hash is the one the person approved (ADR 0050). Unknown: `panelNotFound`.
    func ready(_ name: String, project: Project?, checkout: URL?) async throws -> Readiness {
        let catalog = catalog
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
            return .refused(Refusal(error: PanelRunError(message: error.message, at: now()), problem: error.isNewerAPI ? .needsNewer : nil))
        }
        if definition.source == .project {
            guard let hash = lookup.1 else {
                return .refused(Refusal(error: PanelRunError(message: "Couldn't read the panel's folder", at: now())))
            }
            let approved = project?.trustedPanels?[definition.name]
            guard approved == hash else {
                return .refused(Refusal(approval: PanelApproval(
                    panel: definition.name, path: definition.folder.path, hash: hash, changed: approved != nil, capabilities: manifest.capabilities)))
            }
        }
        return .run(definition, manifest)
    }

    /// Runs `work` where `stop()` cancels and awaits it, and refuses it once stopped. `question` ends the run of an older one, and
    /// doesn't run beside a newer one (requests may overtake each other). Throws only cancellation and that refusal.
    func outsideTabs<Output: Sendable>(
        _ question: Question? = nil, _ work: @escaping @Sendable () async throws -> Output
    ) async throws -> Result<Output, any Error> {
        // Checked after the caller's awaits: `stop()` may have run during them, and it waits only for the runs it holds.
        guard !stopped else { throw ProtocolError(code: .unsupported, message: "Percolator is stopping") }
        if let question {
            let others = checks.values.filter { $0.question?.ask.form == question.ask.form && $0.question?.prop == question.prop }
            guard !others.contains(where: { ($0.question?.ask.number ?? 0) > question.ask.number }) else { throw CancellationError() }
            for older in others { older.cancel() }
        }
        let id = UUID()
        let run = Task { try await work() }
        checks[id] = OutsideRun(question: question, cancel: { run.cancel() }, ended: { _ = await run.result })
        let result = await withTaskCancellationHandler { await run.result } onCancel: { run.cancel() }
        checks[id] = nil
        if case .failure(let error) = result, error is CancellationError { throw CancellationError() }
        return result
    }

    func runError(of error: any Error) -> PanelRunError {
        if let failure = error as? PanelRunFailure { return Self.runError(failure, at: now()) }
        return PanelRunError(message: error.localizedDescription, at: now())
    }

    /// A run's `context`: where it runs, plus the state its manifest's `context` declares (#1479).
    /// `session` may have been read a while ago: its tabs are read again here.
    func context(manifest: PanelManifest, session: Session?, project: Project?, checkout: URL) async -> PanelContext {
        var context = PanelContext(host: hostID, project: project, session: session, checkout: checkout, branch: session.flatMap(Self.branch(of:)))
        let fields = manifest.contextFields
        if fields.contains(.sessions), let project { context.sessions = await store.sessions(in: project.id) }
        if fields.contains(.workItems) { context.workItems = await store.sessionsOnWorkItems }
        if fields.contains(.tabs), let session {
            context.tabs = true
            context.session = await store.session(session.id) ?? session
        }
        return context
    }
}
