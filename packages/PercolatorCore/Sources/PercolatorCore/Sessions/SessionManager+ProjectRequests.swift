import Foundation
import os
import PercolatorProtocol

private let projectRequestLogger = Logger(subsystem: "dev.percolator.daemon", category: "project-request")

/// What the project requests need of the host beyond the manager.
struct ProjectRequestHost: Sendable {
    /// The host's home (a temp folder in tests).
    var home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    var syncedHomeFolders: @Sendable () -> Set<String> = { FolderRisks.syncedHomeFolders() }
}

/// Agents asking for a project (#1732, ADR 0078): a card the person answers, never a right of the agent's. Kept in
/// `Session.projectRequests`, never expiring, and an answered one until its agent heard the outcome, a turn
/// (`ChildEvent.Kind.project`): events alone are lost with the daemon. Everything
/// an agent sends is checked and cleaned here, and an Allow acts on the person's values only.
extension SessionManager {
    static let maxProjectRequestsPerSession = 3
    /// Waiting requests the host holds, across sessions.
    static let maxProjectRequests = 8
    private static let maxPathBytes = 1024

    /// The daemon's own; tests too. Weak: both hold the manager.
    func setProjectMakers(cloner: ProjectCloner, creator: ProjectCreator) { (projectCloner, projectCreator) = (cloner, creator) }

    // MARK: Asking

    /// `session.requestProject` (tool only): stores the request for the person, or answers with the project a folder already is.
    public func requestProject(_ params: ProjectRequestParams, agent agentID: AgentID? = nil) async throws -> ProjectRequested {
        guard let session = await store.session(params.sessionID) else { throw Self.refused("No such session \(params.sessionID)", .notFound) }
        guard session.status != .archived else { throw Self.refused("The session is archived") }
        guard !archivingSessions.contains(session.id) else { throw Self.beingArchived }
        let reason = Self.displayText(params.reason, limit: ProjectRequest.maxReasonLength)
        guard !reason.isEmpty else { throw Self.refused("Say why in `reason`: the person reads it before they answer") }
        var request = ProjectRequest(
            id: UUID().uuidString.lowercased(), kind: params.kind, name: params.name.map(DeviceName.cleaned).flatMap { $0.isEmpty ? nil : $0 },
            space: try await requestedSpace(params.space, for: session), reason: reason, requestedAt: now(), agentID: session.starter(agentID)?.id)
        switch params.kind {
        case .folder:
            guard let path = params.path else { throw Self.refused("Name the folder to add") }
            let found = try await requestedFolder(path)
            if let project = found.project { return ProjectRequested(project: await described(project)) }
            (request.path, request.risk) = (found.path, found.risk)
        case .clone:
            do { request.url = try CloneSource(parsing: params.url ?? "").url } catch { throw ProjectCloner.refusal(error) }
        case .create:
            guard let name = request.name, ProjectDestination.isValidName(name) else {
                throw Self.refused("A new project needs a name that can be a folder's")
            }
        }
        if params.kind != .folder, let parent = params.parent { request.parent = try cleanPath(parent) }
        return ProjectRequested(requestID: try await keep(request, for: session.id))
    }

    /// The id it waits under: an identical waiting request's own.
    func keep(_ request: ProjectRequest, for session: SessionID) async throws -> String {
        let elsewhere = await store.pendingProjectRequestCount(excluding: session)
        let claim = ProjectRequestClaim()
        // Archived while its folder was looked at: archiving dropped its requests.
        guard !archivingSessions.contains(session) else { throw Self.beingArchived }
        _ = try await store.updateSession(session, durable: true) { session in
            guard session.status != .archived else {
                claim.refusal = Self.refused("The session is archived")
                return
            }
            let waiting = (session.projectRequests ?? []).filter { $0.state != .answered }
            if let same = waiting.first(where: { $0.isSameAsk(as: request) }) {
                claim.request = same
                return
            }
            guard waiting.count < Self.maxProjectRequestsPerSession, elsewhere + waiting.count < Self.maxProjectRequests else {
                claim.refusal = Self.refused("Too many project requests are waiting for the person's answer", .personDenied)
                return
            }
            session.projectRequests = (session.projectRequests ?? []) + [request]
            claim.request = request
        }
        if let refusal = claim.refusal { throw refusal }
        return claim.request?.id ?? request.id
    }

    /// A space by id or name; nil = that of the session's project.
    private func requestedSpace(_ asked: String?, for session: Session) async throws -> SpaceID? {
        let layout = await store.snapshot.sidebar ?? .empty
        guard let asked = asked?.trimmingCharacters(in: .whitespacesAndNewlines), !asked.isEmpty else {
            return layout.space(containing: session.projectID) ?? layout.spaces.first?.id
        }
        if let space = layout.spaces.first(where: { $0.id.description == asked }) { return space.id }
        if let space = layout.spaces.first(where: { $0.name.compare(asked, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame }) { return space.id }
        throw Self.refused("No such space. This host's spaces: \(layout.spaces.map(\.name).joined(separator: ", "))")
    }

    /// An absolute path the person can read as it is: nothing invisible, nothing that turns the text around.
    private func cleanPath(_ raw: String) throws -> String {
        let path = try HostBrowser.absolute(raw.trimmingCharacters(in: .newlines), home: projectRequestHost.home)
        guard DeviceName.isClean(path), path.utf8.count <= Self.maxPathBytes else { throw Self.refused("That path can't be used") }
        return path
    }

    private struct RequestedFolder {
        var path: String
        var risk: FolderRisk?
        var project: Project?
    }

    /// The folder as the person is asked about it: what `addProject` would register, or unopened where macOS guards it (its
    /// prompt would show on a Mac nobody may be at, for something nobody allowed).
    private func requestedFolder(_ raw: String) async throws -> RequestedFolder {
        let path = URL(fileURLWithPath: try cleanPath(raw), isDirectory: true).standardized.path
        let home = projectRequestHost.home
        func isGuarded(_ path: String) -> Bool {
            HostBrowser.isPrivacyProtected(path, home: home.path) || HostBrowser.isPrivacyProtected(path, home: home.canonicalized.path)
        }
        var folder = path
        if !isGuarded(path) {
            folder = URL(fileURLWithPath: path, isDirectory: true).canonicalized.path
            if !isGuarded(folder) { folder = try await projectRoot(at: path).root.path }
        }
        // A link may lead to a name that hides what it is.
        return try await requestedFolder(at: try cleanPath(folder))
    }

    private func requestedFolder(at path: String) async throws -> RequestedFolder {
        let risks = FolderRisks(home: projectRequestHost.home, syncedHomeFolders: projectRequestHost.syncedHomeFolders())
        return RequestedFolder(path: path, risk: risks.risk(of: path), project: await project(at: path))
    }

    private func project(at path: String) async -> Project? {
        let caseInsensitive = caseInsensitiveOverride ?? URL(fileURLWithPath: path, isDirectory: true).isOnCaseInsensitiveVolume
        return await store.projects.first { URL.pathsMatch($0.path, path, caseInsensitive: caseInsensitive) && !removingProjects.contains($0.id) }
    }

    private func described(_ project: Project) async -> ProjectRequested.Added {
        let layout = await store.snapshot.sidebar ?? .empty
        let space = layout.space(containing: project.id)
        return ProjectRequested.Added(id: project.id, name: project.name, path: project.path, space: layout.spaces.first { $0.id == space }?.name)
    }

    // MARK: Answering

    /// `session.answerProjectRequest` (person only). An Allow answers once the project is there, or git has started; one that
    /// can't be done throws and leaves the request waiting, which the agent isn't told: nothing was decided.
    public func answerProjectRequest(_ params: ProjectRequestAnswerParams) async throws {
        let claim = ProjectRequestClaim()
        guard let session = await store.session(params.sessionID), session.status != .archived else { throw Self.noSuchRequest }
        let allow = params.answer == .allow
        _ = try await store.updateSession(session.id, durable: true) { session in
            guard var request = session.projectRequests?.first(where: { $0.id == params.requestID }), request.state != .answered else { return }
            guard request.isPending else {
                claim.refusal = Self.refused("The project is being added already")
                return
            }
            if allow {
                if request.kind == .folder, params.path != request.path {
                    claim.refusal = Self.changed
                    return
                }
                if request.kind == .create {
                    // The folder's too: as they typed and saw it, or refused, never made into another one.
                    let name = params.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    guard ProjectDestination.isValidName(name) else {
                        claim.refusal = Self.refused(name.isEmpty ? "Give the project a name" : "That name can't be a folder's")
                        return
                    }
                    request.name = name
                } else {
                    request.name = params.name.map(DeviceName.cleaned).flatMap { $0.isEmpty ? nil : $0 }
                }
                if request.kind != .folder, params.parent == nil {
                    claim.refusal = Self.refused("Choose a location")
                    return
                }
                (request.space, request.parent) = (params.space, request.kind == .folder ? nil : params.parent)
                (request.state, request.failure, request.cloneID) = (.working, nil, nil)
                session.setProjectRequest(request)
            } else {
                (request.state, request.failure) = (.answered, nil)
                session.setProjectRequest(request)
            }
            claim.request = request
        }
        if let refusal = claim.refusal { throw refusal }
        guard let request = claim.request else { throw Self.noSuchRequest }
        guard allow else { return await tell(.denied(what: request.what), of: request, in: session.id) }
        do {
            try await carryOut(request, git: params.git ?? true, in: session.id)
        } catch {
            projectRequestLogger.notice("An allowed project request failed: \(String(describing: error), privacy: .private)")
            await reopen(request.id, in: session.id)
            throw error
        }
    }

    private func carryOut(_ request: ProjectRequest, git: Bool, in session: SessionID) async throws {
        switch request.kind {
        case .folder:
            let path = request.path ?? ""
            let root = try await projectRoot(at: path).root.path
            guard URL.pathsMatch(root, path, caseInsensitive: caseInsensitiveOverride ?? URL(fileURLWithPath: root).isOnCaseInsensitiveVolume) else {
                let found = try await requestedFolder(at: try cleanPath(root))
                try await change(request.id, in: session) { ($0.path, $0.risk) = (found.path, found.risk) }
                throw Self.changed
            }
            await finish(request, with: try await addProject(path: path, space: request.space, named: request.name, expecting: root), in: session)
        case .create:
            guard let projectCreator else { throw Self.refused("Creating projects isn't available") }
            let project = try await projectCreator.create(name: request.name ?? "", parent: request.parent ?? "", git: git, space: request.space)
            await finish(request, with: project, in: session)
        case .clone:
            guard let projectCloner else { throw Self.refused("Cloning isn't available") }
            let clone = try await projectCloner.start(
                url: request.url ?? "", parent: request.parent ?? "", space: request.space, projectName: request.name)
            // The clone goes on even when this can't be stored: the project is the person's, whoever asked.
            _ = try? await change(request.id, in: session) { $0.cloneID = clone.id }
            Task { await self.follow(clone, for: request, in: session) }
        }
    }

    /// Settles the request once its clone ended. A failed one waits for the person again, so its clone is forgotten: nobody
    /// has to clear it in Add Project too.
    private func follow(_ clone: ProjectClone, for request: ProjectRequest, in session: SessionID) async {
        guard let projectCloner else { return }
        let ended = await projectCloner.finished(clone.id)
        if let id = ended?.projectID, let project = await store.project(id) { return await finish(request, with: project, in: session) }
        // Forgotten before this looked: what it made tells.
        if ended == nil, let project = await project(at: clone.path) { return await finish(request, with: project, in: session) }
        // The daemon stops: the next start settles it.
        guard ended?.failure?.kind != .interrupted else { return }
        guard await reopen(request.id, in: session, failure: ended?.failure) else { return }
        guard let failure = ended?.failure else { return }
        await projectCloner.cancel(clone.id)
        await tell(.failed(what: request.what, reason: failure.told), of: request, in: session)
    }

    private func finish(_ request: ProjectRequest, with project: Project, in session: SessionID) async {
        _ = try? await change(request.id, in: session) { ($0.state, $0.cloneID, $0.projectID) = (.answered, nil, project.id) }
        await tell(.added(await described(project)), of: request, in: session)
    }

    /// Whether it was still there.
    @discardableResult
    private func reopen(_ id: String, in session: SessionID, failure: ProjectCloneFailure? = nil) async -> Bool {
        (try? await change(id, in: session) { ($0.state, $0.cloneID, $0.failure) = (.pending, nil, failure) }) ?? false
    }

    @discardableResult
    private func change(_ id: String, in session: SessionID, _ change: @escaping @Sendable (inout ProjectRequest) -> Void) async throws -> Bool {
        let claim = ProjectRequestClaim()
        _ = try await store.updateSession(session, durable: true) { session in
            guard var request = session.projectRequests?.first(where: { $0.id == id }) else { return }
            change(&request)
            session.setProjectRequest(request)
            claim.request = request
        }
        return claim.request != nil
    }

    private func tell(_ kind: ChildEvent.ProjectKind, of request: ProjectRequest, in session: SessionID) async {
        await enqueuePlanEvent(Self.event(kind, of: request), for: session)
    }

    private static func event(_ kind: ChildEvent.ProjectKind, of request: ProjectRequest) -> ChildEvent {
        // A failed one waits for the person again: it stays whatever its agent heard.
        let isAnswered = if case .failed = kind { false } else { true }
        return ChildEvent(childName: "", kind: .project(kind), agent: request.agentID, projectRequest: isAnswered ? request.id : nil)
    }

    /// Their agent's turn about them started: nothing is left to do for these.
    func forgetHeardProjectRequests(_ ids: [String], in session: SessionID) async {
        guard !ids.isEmpty else { return }
        _ = try? await store.updateSession(session, durable: true) { session in
            for id in ids where session.projectRequests?.contains(where: { $0.id == id && $0.state == .answered }) == true {
                session.removeProjectRequest(id)
            }
        }
    }

    // MARK: Restart

    /// Before serving: what the previous daemon was still adding either is there, or waits for the person again, and what it
    /// didn't get to tell is told. The agents hear it with `deliverAllChildEvents`.
    func settleProjectRequests() async {
        for session in await store.snapshot.sessions where session.status != .archived {
            for request in session.projectRequests ?? [] where !request.isPending {
                if request.state == .answered {
                    guard let id = request.projectID else {
                        append(Self.event(.denied(what: request.what), of: request), to: session.id)
                        continue
                    }
                    if let project = await store.project(id) {
                        append(Self.event(.added(await described(project)), of: request), to: session.id)
                    } else {
                        // Removed since: nothing to tell.
                        _ = try? await store.updateSession(session.id, durable: true) { $0.removeProjectRequest(request.id) }
                    }
                } else if let path = request.destination(home: projectRequestHost.home), let project = await project(at: path) {
                    _ = try? await change(request.id, in: session.id) { ($0.state, $0.cloneID, $0.projectID) = (.answered, nil, project.id) }
                    append(Self.event(.added(await described(project)), of: request), to: session.id)
                } else {
                    await reopen(request.id, in: session.id, failure: request.kind == .clone ? ProjectCloneFailure(kind: .interrupted) : nil)
                }
            }
        }
    }

    private static let noSuchRequest = refused("No such project request", .notFound)
    private static let changed = refused("The folder to add changed since it was shown: look at it again")

    private static func refused(_ message: String, _ code: ProtocolError.Code = .invalidRequest) -> ProtocolError {
        ProtocolError(code: code, message: message)
    }
}

/// Set by a store mutation that ran on the store's actor, read after it returns.
private final class ProjectRequestClaim: @unchecked Sendable {
    var request: ProjectRequest?
    var refusal: ProtocolError?
}

extension ProjectRequest {
    /// What it is for, as its agent reads it.
    var what: String {
        switch kind {
        case .folder: "add \(path ?? "")"
        case .clone: "clone \(url ?? "")"
        case .create: "create “\(name ?? "")”"
        }
    }

    func isSameAsk(as other: ProjectRequest) -> Bool {
        isPending && (kind, path, url, name, space) == (other.kind, other.path, other.url, other.name, other.space)
            && parent == other.parent && agentID == other.agentID
    }

    /// The folder an allowed request's project has.
    fileprivate func destination(home: URL) -> String? {
        let folder: String? = switch kind {
        case .folder: nil
        case .clone: url.flatMap { try? CloneSource(parsing: $0).name }
        case .create: name
        }
        if kind == .folder { return path }
        guard let folder, let parent, let absolute = try? HostBrowser.absolute(parent, home: home) else { return nil }
        return URL(fileURLWithPath: absolute, isDirectory: true).canonicalized.appending(path: folder).path
    }
}

extension ProjectCloneFailure {
    /// For the agent that asked. git's words are the server's: `ChildEvent.quoted` cuts them.
    fileprivate var told: String {
        switch kind {
        case .signIn: "this host isn't signed in to the repository's server, or has no access"
        case .sshKey: "the server refused this host's SSH keys"
        case .hostKey: "the server's SSH key isn't known on this host, or changed"
        case .notFound: "there is no such repository, or this host's account can't see it"
        case .network: "the server couldn't be reached"
        case .stalled: "the server stopped answering"
        case .interrupted: "Percolator was restarted"
        case .other: message.map { "git said: \($0)" } ?? "git failed"
        }
    }
}

extension Session {
    fileprivate mutating func setProjectRequest(_ request: ProjectRequest) {
        guard let index = projectRequests?.firstIndex(where: { $0.id == request.id }) else { return }
        projectRequests?[index] = request
    }

    fileprivate mutating func removeProjectRequest(_ id: String) {
        projectRequests?.removeAll { $0.id == id }
        if projectRequests?.isEmpty == true { projectRequests = nil }
    }
}
