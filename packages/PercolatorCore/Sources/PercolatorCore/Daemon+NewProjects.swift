import Foundation
import PercolatorProtocol

/// What makes projects on the host: clones and new ones.
extension Daemon {
    static func makeProjectMakers(
        registry: ProcessGroupRegistry, testConfig: URL?, base: @escaping @Sendable () async -> [String: String], manager: SessionManager, store: StateStore,
        keepAwake: KeepAwake?
    ) async -> (ProjectCloner, ProjectCreator) {
        let turns = ProjectTurns()
        let cloner = makeCloner(turns: turns, registry: registry, testConfig: testConfig, base: base, manager: manager, store: store, keepAwake: keepAwake)
        let creator = makeCreator(turns: turns, testConfig: testConfig, base: base, manager: manager, store: store, cloner: cloner)
        await manager.setProjectMakers(cloner: cloner, creator: creator)
        return (cloner, creator)
    }

    /// Clones into new projects (#1726).
    private static func makeCloner(
        turns: ProjectTurns, registry: ProcessGroupRegistry, testConfig: URL?, base: @escaping @Sendable () async -> [String: String], manager: SessionManager, store: StateStore,
        keepAwake: KeepAwake?
    ) -> ProjectCloner {
        ProjectCloner(
            options: .daemon(registry: registry, testConfig: testConfig), turns: turns, environment: base,
            addProject: { try await manager.addProject(path: $0, space: $1, named: $2) }, publish: { clones in
                await store.setProjectClones(clones)
                await keepAwake?.setCloning(clones.contains(where: \.isRunning))
            })
    }

    /// Creates projects (#368).
    static func makeCreator(
        turns: ProjectTurns, testConfig: URL?, base: @escaping @Sendable () async -> [String: String], manager: SessionManager, store: StateStore,
        cloner: ProjectCloner
    ) -> ProjectCreator {
        var options = ProjectCreator.Options()
        options.globalConfig = testConfig
        return ProjectCreator(
            options: options, turns: turns, environment: base,
            refusal: { folder in
                if await cloner.isTaken(folder.path) { return "A repository is being cloned to \(folder.path)" }
                let caseInsensitive = folder.isOnCaseInsensitiveVolume
                let known = await store.projects.contains { URL.pathsMatch($0.path, folder.path, caseInsensitive: caseInsensitive) }
                return known ? "\(folder.path) is already a project" : nil
            },
            addProject: { try await manager.addProject(path: $0, space: $2, named: $1) })
    }

    /// What reads the conversations in every provider home (#1728). The person's own homes only for a daemon on its default
    /// home, as with the conversation move: a fixture or test daemon must never show the person's folders.
    static func conversationReader(
        accounts: AccountStore, providers: AgentProviders, includesPersons: Bool
    ) -> @Sendable () async -> (@Sendable ((URL) -> Bool) -> [ProviderID: [StoredConversation]]) {
        {
            let homes = await accounts.conversationHomes(includesPersons: includesPersons)
            return { mayRead in
                homes.reduce(into: [:]) {
                    $0[$1.provider, default: []] += providers[$1.provider]?.storedConversations(in: $1.directory, mayRead: mayRead) ?? []
                }
            }
        }
    }
}
