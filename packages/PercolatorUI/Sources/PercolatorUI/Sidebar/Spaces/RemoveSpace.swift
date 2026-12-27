import Foundation
import PercolatorClient
import PercolatorProtocol

/// What Remove Space asks (#1580): one choice for all the space's projects. Pure, from the store as it is now.
public struct RemoveSpaceConfirmation: Equatable, Sendable {
    public let space: SidebarSpace
    /// The space's projects, groups' members included, each with the work its removal would stop.
    public let projects: [RemoveProjectConfirmation]
    /// Their sessions that aren't archived.
    public let sessionCount: Int
    public let liveWork: LiveWork
    /// The other spaces, in order.
    public let destinations: [SidebarSpace]
    /// The neighbour its projects move to unless the person picks another: the space before it, else the one after.
    public let defaultDestination: SpaceID

    /// Nil when the space is gone, or is the host's last one (never removed).
    public init?(
        space id: SpaceID, layout: SidebarLayout, projects: [Project], sessions: [Session], queues: [ProjectID: ProjectMergeQueue] = [:]
    ) {
        guard let index = layout.spaces.firstIndex(where: { $0.id == id }), layout.spaces.count > 1 else { return nil }
        space = layout.spaces[index]
        destinations = layout.spaces.filter { $0.id != id }
        defaultDestination = destinations[max(index - 1, 0)].id
        let ids = SidebarLayout(entries: layout.entries(in: id)).projectIDs
        let byID = Dictionary(projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.projects = ids.compactMap { byID[$0] }.map {
            RemoveProjectConfirmation(project: $0, sessions: sessions, queue: queues[$0.id])
        }
        let own = sessions.filter { $0.status != .archived && ids.contains($0.projectID) }
        // Workspaces aren't sessions to the person (ADR 0067); their work stops all the same.
        let workspaces = Set(projects.compactMap(\.workspaceSessionID))
        sessionCount = own.count { !workspaces.contains($0.id) }
        liveWork = LiveWork.count(in: own)
    }

    @MainActor public init?(space id: SpaceID, store: DaemonStore) {
        self.init(space: id, layout: store.sidebar, projects: store.projects, sessions: store.sessions, queues: store.mergeQueues)
    }

    /// A space without projects goes without a question.
    public var asks: Bool { !projects.isEmpty }

    public var title: String { String(localized: "Remove “\(space.name)”?", bundle: #bundle) }

    /// "It has 3 projects and 4 sessions."
    public var summary: String {
        let projects = projects.count == 1
            ? String(localized: "1 project", bundle: #bundle) : String(localized: "\(projects.count) projects", bundle: #bundle)
        guard sessionCount > 0 else { return String(localized: "It has \(projects).", bundle: #bundle) }
        return String(localized: "It has \(projects) and \(sessionsText).", bundle: #bundle)
    }

    /// Under "Remove projects from Percolator": the work that stops first, then what goes and what stays.
    public var removalDetail: String {
        var sentences: [String] = []
        if !liveWork.isIdle {
            sentences.append(String(localized: "Stops \(RunningWorkMessage.subject(liveWork)).", bundle: #bundle))
        }
        switch projects.reduce(0, { $0 + $1.queuedLandings }) {
        case 0: break
        case 1: sentences.append(String(localized: "1 submission in the merge queue won't land.", bundle: #bundle))
        case let count: sentences.append(String(localized: "\(count) submissions in merge queues won't land.", bundle: #bundle))
        }
        sentences.append(sessionCount > 0
            ? String(localized: "Removes \(sessionsText) and archived history.", bundle: #bundle)
            : String(localized: "Removes archived history.", bundle: #bundle))
        sentences.append(String(localized: "Files and worktrees stay on disk.", bundle: #bundle))
        return sentences.joined(separator: " ")
    }

    private var sessionsText: String {
        sessionCount == 1 ? String(localized: "1 session", bundle: #bundle) : String(localized: "\(sessionCount) sessions", bundle: #bundle)
    }
}

/// Remove Space after its question (#1580), the same in both apps.
public enum RemoveSpaceFlow {
    public enum Choice: Equatable, Sendable {
        case move(into: SpaceID)
        case removeProjects
    }

    public enum Outcome: Equatable, Sendable {
        case removed
        /// Another client removed it first.
        case gone
        /// It stays with what remains; the alert's text.
        case failed(String)
    }

    /// Moving is one atomic op. Removing takes the projects the question named one by one, then the space: the first that
    /// can't go stops it, and the space stays with what remains (ADR 0060). Only work the question named is stopped.
    @MainActor
    public static func remove(_ confirmation: RemoveSpaceConfirmation, choice: Choice, store: DaemonStore) async -> Outcome {
        let id = confirmation.space.id
        guard store.sidebar.spaces.contains(where: { $0.id == id }) else { return .gone }
        do {
            switch choice {
            case .move(let target):
                try await store.applySidebar([.deleteSpace(id, into: target)])
            case .removeProjects:
                for project in confirmation.projects {
                    // Gone, or moved to another space since the question: not this removal's.
                    guard store.sidebar.space(containing: project.projectID) == id else { continue }
                    if let refusal = await remove(project, store: store) { return .failed(refusal) }
                }
                return try await removeEmptied(confirmation, store: store)
            }
            return .removed
        } catch {
            return .failed(ErrorMessage.text(for: error))
        }
    }

    /// Why `named` stays; nil once it is gone.
    @MainActor
    private static func remove(_ named: RemoveProjectConfirmation, store: DaemonStore) async -> String? {
        guard let project = store.projects.first(where: { $0.id == named.projectID }) else { return nil }
        let now = RemoveProjectConfirmation(project: project, sessions: store.sessions, queue: store.mergeQueue(of: project.id))
        guard named.covers(now) else { return workStarted(in: named) }
        switch await RemoveProjectFlow.remove(named, removeWorktrees: false, store: store) {
        case .removed, .gone: return nil
        case .askAgain: return workStarted(in: named)
        case .failed(let text): return text
        }
    }

    private static func workStarted(in project: RemoveProjectConfirmation) -> String {
        String(localized: "Work started in “\(project.projectName)”, so it and the space were kept.", bundle: #bundle)
    }

    /// The space and its groups, now empty. A project that came into the space since the question keeps both.
    @MainActor
    private static func removeEmptied(_ confirmation: RemoveSpaceConfirmation, store: DaemonStore) async throws -> Outcome {
        let id = confirmation.space.id
        guard store.sidebar.spaces.contains(where: { $0.id == id }) else { return .gone }
        guard let left = RemoveSpaceConfirmation(space: id, store: store) else {
            return .failed(String(localized: "“\(confirmation.space.name)” is the last space, so it was kept.", bundle: #bundle))
        }
        guard !left.asks else {
            return .failed(String(localized: "A project was added to “\(left.space.name)” meanwhile, so the space was kept.", bundle: #bundle))
        }
        var ops = store.sidebar.entries(in: id).compactMap { entry -> SidebarOp? in
            if case .group(let group) = entry { .deleteGroup(group.id) } else { nil }
        }
        ops.append(.deleteSpace(id, into: left.defaultDestination))
        while !ops.isEmpty {
            try await store.applySidebar(Array(ops.prefix(SidebarApplyParams.maxOps)))
            ops.removeFirst(min(SidebarApplyParams.maxOps, ops.count))
        }
        return .removed
    }
}
