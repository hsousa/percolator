import Foundation
import PercolatorProtocol

extension SessionManager {
    /// `session.spawn` (#699, ADR 0012): a session's agent creates a child session. Depth 1: a child's spawn is refused
    /// (`permissionDenied`). Child defaults: the parent's project, a new worktree off `base` (else the configured default
    /// branch) or the project root, the parent's provider (unless `provider`) and account, named from the prompt.
    ///
    /// Consent: a live budget covers it silently; every child may run at once (ADR 0023). No budget, or an exhausted one,
    /// raises a spawn approval; Allow stores a budget of the host's `sessions.spawnBudget` (this spawn counted, a live one
    /// kept). Deny, expiry or the tool going away refuse it (`personDenied`). A detached child still counts against `spent`.
    public func spawnSession(_ params: SessionSpawnParams, asker: UUID? = nil) async throws -> SessionCreated {
        let prompt = params.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, prompt.utf8.count <= SessionSpawnParams.maxPromptBytes else {
            throw ProtocolError(code: .invalidRequest, message: "A spawned session needs a prompt of at most \(SessionSpawnParams.maxPromptBytes) bytes")
        }
        let trimmedCompletion = params.completion?.trimmingCharacters(in: .whitespacesAndNewlines)
        let completion = trimmedCompletion?.isEmpty == false ? trimmedCompletion : nil
        guard (completion?.utf8.count ?? 0) <= SessionSpawnParams.maxCompletionBytes else {
            throw ProtocolError(code: .invalidRequest, message: "A completion request is at most \(SessionSpawnParams.maxCompletionBytes) bytes")
        }
        let parent = try await spawningParent(params.sessionID)
        // A project that vanished meanwhile makes the create itself fail `notFound`.
        let project = await store.project(parent.projectID)
        let root = params.projectRoot == true || project?.isGitRepository != true
        let base = params.base.flatMap { $0.isEmpty ? nil : $0 }
        // The child's own pick (#938), checked like the status bar's before the person is asked or the budget touched.
        let provider = params.provider ?? parent.agents.first?.provider
        let settings = AgentSettings(model: params.model, effort: params.effort)
        if !settings.isEmpty {
            let effective: ProviderID
            if let provider { effective = provider } else if let project { effective = await usableDefaultProvider(of: project) ?? .claude } else { effective = .claude }
            try await validateSettings(settings, provider: effective, project: project)
        }

        if parent.spawnBudget?.isExhausted ?? true {
            var workspace = root ? "the project root" : "a new worktree off \(base.map { PersonOnly.quoted($0, or: "the default branch") } ?? "the default branch")"
            if let provider = params.provider, !provider.rawValue.isEmpty {
                workspace += ", with \(PersonOnly.quoted(provider.rawValue, or: "another provider"))"
            }
            if let model = settings.model { workspace += ", model \(PersonOnly.quoted(model, or: "another model"))" }
            if let effort = settings.effort { workspace += ", effort \(PersonOnly.quoted(effort, or: "another effort"))" }
            let outcome = await spawnApprovals.ask(
                session: parent.id, sessionName: parent.name, promptExcerpt: Self.spawnExcerpt(prompt), workspace: workspace, asker: asker
            )
            switch outcome {
            case .allowed:
                // The person took their time: the parent may be gone, and a concurrent approval may have stored a budget already.
                let current = try await spawningParent(parent.id)
                let total: Int
                if let project { total = await configs.config(for: project).spawnBudget } else { total = SpawnBudget.defaultMax }
                if current.spawnBudget?.isExhausted ?? true {
                    _ = try await store.updateSession(parent.id) { session in
                        if session.spawnBudget?.isExhausted ?? true { session.spawnBudget = SpawnBudget(max: total) }
                    }
                }
            case .denied:
                throw ProtocolError(code: .personDenied, message: "The person didn't allow this session to create a session")
            case .expired:
                throw ProtocolError(code: .personDenied, message: "The person didn't answer the request to create a session in time")
            case .askerGone:
                throw ProtocolError(code: .personDenied, message: "The request to create a session was cancelled")
            case .tooMany:
                throw ProtocolError(code: .personDenied, message: "Too many requests to create a session are waiting for the person")
            }
        }
        // Counted before the create, undone if it fails: a failed create never uses up the person's budget.
        let counted = try await countSpawn(parent.id)
        do {
            let created = try await createSession(
                SessionCreateParams(
                    projectID: parent.projectID, name: "", workspace: root ? .root : .newWorktree(branch: nil, baseRef: base),
                    accountID: parent.accountID, prompt: prompt, autoName: true,
                    provider: provider, settings: settings.isEmpty ? nil : settings
                ),
                parentID: parent.id,
                promptSuffix: completion.map(Self.completionInstruction)
            )
            return created
        } catch {
            if counted { await uncountSpawn(parent.id) }
            throw error
        }
    }

    /// The daemon-worded line appended to a child's first prompt (#943): the parent's authorisation at creation, so the child
    /// reports through `session_report` and never needs a `session_send` nobody approved. `completion` is one parent-written
    /// request; markup that could end the prompt's element is neutralised like a relayed message.
    static func completionInstruction(_ completion: String) -> String {
        "\n\n[Percolator] When your work is finished, blocked or failed, call `session_report`; it reaches the session that started you, "
            + "so don't `session_send` for it. That session asked you to include in the report: \(SessionMessage.quotedText(completion))"
    }

    /// A tool connection ended: the approvals it was waiting on end with it.
    public func spawnAskerGone(_ asker: UUID) async {
        await spawnApprovals.askerGone(asker)
    }

    /// `session.revokeSpawnBudget` (person-only): the next spawn asks again. Children already running keep running.
    public func revokeSpawnBudget(_ sessionID: SessionID) async throws -> Session {
        guard await store.session(sessionID) != nil else { throw ProtocolError(code: .notFound, message: "No such session \(sessionID)") }
        return try await store.updateSession(sessionID) { $0.spawnBudget = nil }
    }

    /// `session.detach` (person-only, #704): the child stops being its parent's (`parentID` nil), saved at once and published
    /// as `session.upserted`. `notFound` for an unknown session, `invalidRequest` when it has no parent (so a second detach
    /// fails). The parent's budget `spent` is untouched: a detached child still counts. The parent hears it once
    /// (`noteChildDetached`, #700).
    public func detachSession(_ sessionID: SessionID) async throws -> Session {
        guard let session = await store.session(sessionID) else { throw ProtocolError(code: .notFound, message: "No such session \(sessionID)") }
        guard let parent = session.parentID else { throw ProtocolError(code: .invalidRequest, message: "The session has no parent to detach from") }
        let detached = try await store.updateSession(sessionID, durable: true) { $0.parentID = nil }
        await noteChildDetached(sessionID, from: parent)
        return detached
    }

    /// `session.stop` (#702): interrupts the turn of every agent in the session (an idle one is untouched). `notFound` for an
    /// unknown session. Scope (a tool's own attached children only) is `RequestHandler.allows`'s.
    public func stopSession(_ sessionID: SessionID) async throws -> Session {
        guard let session = await store.session(sessionID) else { throw ProtocolError(code: .notFound, message: "No such session \(sessionID)") }
        for agent in session.agents { try await agents.interrupt(agent.id) }
        return await store.session(sessionID) ?? session
    }

    /// The parent was archived (#702): its children stop being its own (`parentID` nil, saved at once, published as
    /// `session.upserted`) and keep running. Nobody hears of it: the parent is archived, and its pending events and budget
    /// went with it.
    func detachChildren(of parent: SessionID) async {
        for child in await store.children(of: parent) {
            _ = try? await store.updateSession(child.id, durable: true) { $0.parentID = nil }
        }
    }

    /// `session.spawnApproval.answer`: `notFound` when no open approval has the id (answered, expired or gone).
    public func answerSpawnApproval(_ params: SpawnApprovalAnswerParams) async throws {
        guard await spawnApprovals.answer(id: params.requestID, params.answer) else {
            throw ProtocolError(code: .notFound, message: "No such spawn approval")
        }
    }

    /// Open spawn approvals, replayed to a client that says hello later.
    public func pendingSpawnApprovals() async -> [SpawnApprovalRequest] {
        await spawnApprovals.pendingRequests()
    }

    /// The parent a spawn runs for: it exists, isn't archived and isn't itself a child (depth 1).
    private func spawningParent(_ id: SessionID) async throws -> Session {
        guard let parent = await store.session(id) else { throw ProtocolError(code: .notFound, message: "No such session \(id)") }
        guard parent.status != .archived else { throw ProtocolError(code: .invalidRequest, message: "The session is archived") }
        guard parent.parentID == nil else {
            throw ProtocolError(code: .permissionDenied, message: "A session created by another session can't create sessions itself")
        }
        return parent
    }

    /// `spent` + 1 on a live budget, decided inside the store's actor turn: a concurrent spawn that already used the last
    /// of `max` is refused (`personDenied`). False when the parent holds no budget.
    private func countSpawn(_ parent: SessionID) async throws -> Bool {
        let counted = SpawnCounted()
        _ = try await store.updateSession(parent) { session in
            guard let budget = session.spawnBudget, !budget.isExhausted else { return }
            session.spawnBudget?.spent += 1
            counted.value = true
        }
        if counted.value { return true }
        if await store.session(parent)?.spawnBudget != nil {
            throw ProtocolError(code: .personDenied, message: "This session's budget for creating sessions is used up")
        }
        return false
    }

    private func uncountSpawn(_ parent: SessionID) async {
        _ = try? await store.updateSession(parent) { if let spent = $0.spawnBudget?.spent, spent > 0 { $0.spawnBudget?.spent = spent - 1 } }
    }

    /// The prompt as the person sees it: whitespace runs and control characters collapsed, cut at
    /// `SpawnApprovalRequest.maxExcerptLength`.
    static func spawnExcerpt(_ prompt: String) -> String {
        // Control, format and line/paragraph separators (bidi overrides, zero-width) become spaces: the text is the agent's.
        let hidden: Set<Unicode.GeneralCategory> = [.control, .format, .lineSeparator, .paragraphSeparator]
        let plain = String(String.UnicodeScalarView(prompt.unicodeScalars.map { hidden.contains($0.properties.generalCategory) ? " " : $0 }))
        let line = plain.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return String(line.prefix(SpawnApprovalRequest.maxExcerptLength))
    }
}

/// Set by a store mutation that ran on the store's actor, read after it returns.
private final class SpawnCounted: @unchecked Sendable {
    var value = false
}
