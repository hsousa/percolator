import Foundation
import PercolatorClient
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorUI

/// Opens once; every wait before or after returns then.
private actor Gate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if !isOpen { await withCheckedContinuation { waiters.append($0) } }
    }

    func open() {
        isOpen = true
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }
}

/// Add Project on a store, as both apps open it (#1726, #368): who hears how a clone or a creation ended.
@MainActor @Suite(.timeLimit(.minutes(1))) struct AddProjectStoreTests {
    private nonisolated static let host = HostID(rawValue: "mac")
    private nonisolated static let project = Project(id: ProjectID(host: host, local: "w"), name: "Widgets", path: "/h/Code/widgets", isGitRepository: true)
    private nonisolated static let clone = ProjectClone(id: "1", url: "https://github.com/acme/widgets", path: "/h/Code/widgets")

    private final class Link: DaemonLink, Sendable {
        let welcome: Welcome
        let events: AsyncStream<SequencedEvent>
        private let continuation: AsyncStream<SequencedEvent>.Continuation
        private let seq = Mutex<UInt64>(0)
        /// `project.create`, and `project.add` of a repository in `/h/shop`, are answered once this opens.
        let gate = Gate()

        let refusesWeb: Bool

        init(protocolVersion: Int = ProtocolVersion.current, refusesWeb: Bool = false) {
            self.refusesWeb = refusesWeb
            welcome = Welcome(
                protocolVersion: protocolVersion, daemonVersion: "test", hostID: AddProjectStoreTests.host, snapshot: Snapshot(projects: [], sessions: []), seq: 0)
            (events, continuation) = AsyncStream.makeStream(of: SequencedEvent.self)
        }

        func emit(_ event: Event) { continuation.yield(SequencedEvent(seq: seq.withLock { $0 += 1; return $0 }, event: event)) }

        func request(_ request: Request) async throws -> Response {
            if case .projectCreate = request { await gate.wait() }
            if case .projectAdd(let params) = request {
                await gate.wait()
                if params.path.hasSuffix("web"), refusesWeb { return .failure(ProtocolError(code: .invalidRequest, message: "No such folder")) }
                let name = (params.path as NSString).lastPathComponent
                return .project(Project(id: ProjectID(host: AddProjectStoreTests.host, local: name), name: name, path: params.path, isGitRepository: true))
            }
            return switch request {
            case .hostBrowse(let params) where params.path != nil:
                .hostDirectory(HostDirectory(path: params.path ?? "", home: "/h", parent: "/h", entries: [], places: [], projectFolders: []))
            case .hostBrowse: .hostDirectory(HostDirectory(path: "/h/Code", home: "/h", parent: "/h", entries: [], places: [], projectFolders: []))
            case .hostRepositories(let params):
                .hostRepositories(HostRepositories(path: params.path, names: params.path == "/h/shop" ? ["api", "docs", "web"] : []))
            case .hostUsedRepositories:
                .hostUsedRepositories(HostUsedRepositories(home: "/h", repositories: ["api", "docs", "web"].map {
                    UsedRepository(path: "/h/used/\($0)", uses: [UsedRepository.Use(provider: .codex, conversations: 1, lastUsed: Date(timeIntervalSince1970: 0))])
                }))
            case .hostCheckDestination: .hostDestination(HostDestination(path: "/h/Code/widgets", parent: "/h/Code", home: "/h", state: .newFolder))
            case .projectClone: .projectClone(AddProjectStoreTests.clone)
            case .projectCreate(let params):
                params.git ? .failure(ProtocolError(code: .gitIdentityMissing, message: "m")) : .project(AddProjectStoreTests.project)
            default: .accepted
            }
        }

        func close() async { continuation.finish() }
    }

    private struct Connector: DaemonConnecting {
        let link: Link
        func connect() async throws -> any DaemonLink { link }
    }

    /// Add Project filled in with `acme/widgets`, its clone running.
    @MainActor private final class Opened {
        let link: Link
        let store: DaemonStore
        private(set) var draft: AddProjectDraft?
        var isShown = true
        var heard: [String] = []

        init(link: Link = Link()) {
            self.link = link
            store = DaemonStore(connector: Connector(link: link))
        }

        func open(address: String? = nil) async -> AddProjectDraft {
            store.start()
            #expect(await waitFor { store.connection == .connected(daemonVersion: "test") })
            let draft = AddProjectDraft(
                store: store, hostName: "This Mac", isLocal: true, placement: ProjectPlacement(store: store) { nil }, address: address,
                isShown: { [unowned self] _ in isShown }, added: { [unowned self] project, _ in heard.append("added \(project.name)") },
                addedUnseen: { [unowned self] project, _ in heard.append("listed \(project.name)") },
                failedUnseen: { [unowned self] text in heard.append(text) })
            self.draft = draft
            return draft
        }

        func clone() async throws {
            let draft = await open(address: "acme/widgets")
            let clone = try #require(draft.clone)
            #expect(draft.tab == .clone)
            await clone.start()
            #expect(await waitFor { clone.canClone })
            #expect(await draft.commit())
        }

        func end(_ phase: ProjectClone.Phase) async {
            var ended = AddProjectStoreTests.clone
            ended.phase = phase
            if phase == .finished {
                ended.projectID = AddProjectStoreTests.project.id
                link.emit(.projectUpserted(AddProjectStoreTests.project))
            } else {
                ended.failure = ProjectCloneFailure(kind: .network)
            }
            link.emit(.projectClones(ProjectClones(clones: [ended])))
            #expect(await waitFor { store.projectClones == [ended] })
            await store.stop()
        }
    }

    @Test func aCloneWatchedToItsEndIsShown() async throws {
        let opened = Opened()
        try await opened.clone()
        await opened.end(.finished)
        #expect(opened.heard == ["added Widgets"])
    }

    @Test func aFailureShownInTheFormRaisesNoAlert() async throws {
        let opened = Opened()
        try await opened.clone()
        await opened.end(.failed)
        #expect(opened.heard.isEmpty)
    }

    private nonisolated static let failed = "Couldn’t clone acme/widgets. This Mac couldn’t reach GitHub. Check its connection, then try again."

    /// The palette is closed, on another tab, or on another clone's form: nothing closes or moves, and a failure still gets out.
    @Test(arguments: ["closed", "folder", "another"], [ProjectClone.Phase.finished, .failed])
    func oneThatEndsUnwatchedOnlyReports(meanwhile: String, phase: ProjectClone.Phase) async throws {
        let opened = Opened()
        try await opened.clone()
        switch meanwhile {
        case "closed": opened.isShown = false
        case "folder": opened.draft?.tab = .folder
        default: opened.draft?.clone?.cloneAnother()
        }
        await opened.end(phase)
        #expect(opened.heard == [phase == .finished ? "listed Widgets" : Self.failed])
    }

    /// As a clone: what ends unwatched never closes or selects anything.
    @Test(arguments: ["watched", "closed", "folder"], [false, true])
    func aCreationReportsWhereThePersonIs(meanwhile: String, git: Bool) async throws {
        let opened = Opened()
        let draft = await opened.open()
        let create = try #require(draft.create)
        #expect(draft.browsesFolders && draft.primaryTitle == "Add")
        draft.tab = .new
        #expect(!draft.browsesFolders && draft.primaryTitle == "Create")
        await create.start()
        (create.name, create.usesGit) = ("widgets", git)
        #expect(await waitFor { create.canCreate })
        let commit = Task { await draft.commit() }
        #expect(await waitFor { create.isCreating })
        #expect(draft.primaryTitle == nil)
        if meanwhile == "closed" { opened.isShown = false }
        if meanwhile == "folder" { draft.tab = .folder }
        await opened.link.gate.open()
        #expect(await commit.value == !git)
        let failed = NewProjectText.failure(ProtocolError(code: .gitIdentityMissing, message: "m"), hostName: "This Mac", isLocal: true).summary
        switch (meanwhile, git) {
        case ("watched", false): #expect(opened.heard == ["added Widgets"])
        case ("watched", true): #expect(opened.heard.isEmpty && create.failure != nil)
        case (_, false): #expect(opened.heard == ["listed Widgets"])
        case (_, true): #expect(opened.heard == [failed])
        }
        await opened.store.stop()
    }

    /// The repositories of a folder (#1727): the first is shown and the rest are listed, last one first so each joins a group
    /// before the ones sent ahead of it. Anywhere else, or with one refused, all are only listed.
    @Test(arguments: ["watched", "closed", "tab", "folder"], [false, true])
    func severalReportWhereThePersonIs(meanwhile: String, refused: Bool) async throws {
        let opened = Opened(link: Link(refusesWeb: refused))
        let draft = await opened.open()
        await draft.start()
        await draft.browser.open("/h/shop")
        #expect(await waitFor { draft.offersRepositories })
        #expect(draft.primaryTitle == "Add 3 Projects")
        let commit = Task { await draft.commit() }
        #expect(await waitFor { draft.isAdding })
        switch meanwhile {
        case "closed": opened.isShown = false
        case "tab": draft.tab = .new
        case "folder": await draft.browser.open("/h/Code")
        default: break
        }
        await opened.link.gate.open()
        #expect(await commit.value == !refused)
        let failed = "Couldn’t add “web”. \(ErrorMessage.text(for: ProtocolError(code: .invalidRequest, message: "No such folder")))"
        switch (meanwhile, refused) {
        case ("watched", false): #expect(opened.heard == ["listed web", "listed docs", "added api"])
        case ("watched", true):
            #expect(opened.heard == ["listed docs", "listed api"])
            #expect(draft.error == failed && draft.offer?.names == ["web"])
        case (_, false): #expect(opened.heard == ["listed web", "listed docs", "listed api"])
        case (_, true): #expect(opened.heard == ["listed docs", "listed api", failed])
        }
        await opened.store.stop()
    }

    /// The repositories used with an agent (#1728): there is no picked folder, so looking at them is what counts as watching.
    @Test(arguments: ["watched", "closed", "tab", "folders"], [false, true])
    func suggestionsReportWhereThePersonIs(meanwhile: String, refused: Bool) async throws {
        let opened = Opened(link: Link(refusesWeb: refused))
        let draft = await opened.open()
        await draft.start()
        let suggestions = try #require(draft.suggestions)
        #expect(await waitFor { suggestions.isOffered })
        suggestions.isShown = true
        for repository in suggestions.repositories { suggestions.select(repository, true) }
        #expect(draft.primaryTitle == "Add 3 Projects")
        let commit = Task { await draft.commit() }
        #expect(await waitFor { draft.isAdding })
        switch meanwhile {
        case "closed": opened.isShown = false
        case "tab": draft.tab = .new
        case "folders": suggestions.isShown = false
        default: break
        }
        await opened.link.gate.open()
        #expect(await commit.value == !refused)
        let failed = "Couldn’t add “web”. \(ErrorMessage.text(for: ProtocolError(code: .invalidRequest, message: "No such folder")))"
        switch (meanwhile, refused) {
        case ("watched", false): #expect(opened.heard == ["listed web", "listed docs", "added api"])
        case ("watched", true):
            #expect(opened.heard == ["listed docs", "listed api"])
            #expect(draft.error == failed && suggestions.selected.map(\.name) == ["web"])
        case (_, false): #expect(opened.heard == ["listed web", "listed docs", "listed api"])
        case (_, true): #expect(opened.heard == ["listed docs", "listed api", failed])
        }
        await opened.store.stop()
    }

    @Test(arguments: [279, 280]) func anOlderDaemonSuggestsNothing(version: Int) async {
        let opened = Opened(link: Link(protocolVersion: version))
        let draft = await opened.open()
        #expect((draft.suggestions != nil) == (version == 280))
        await opened.store.stop()
    }

    /// Before 278 nothing says what a folder holds: it is added as it always was.
    @Test(arguments: [277, 278]) func anOlderDaemonOffersNoRepositories(version: Int) async {
        let opened = Opened(link: Link(protocolVersion: version))
        let draft = await opened.open()
        #expect((draft.offer != nil) == (version == 278))
        await draft.start()
        await draft.browser.open("/h/shop")
        await opened.link.gate.open()
        #expect(await draft.commit() == (version == 277))
        #expect(opened.heard == (version == 277 ? ["added shop"] : []))
        await opened.store.stop()
    }

    /// An older daemon can't: the step has only the tabs it knows, even for a link.
    @Test(arguments: [(274, [AddProjectDraft.Tab.folder]), (275, [.folder, .clone]), (277, [.folder, .clone, .new])])
    func anOlderDaemonOffersOnlyWhatItCan(version: Int, tabs: [AddProjectDraft.Tab]) async {
        let store = DaemonStore(connector: Connector(link: Link(protocolVersion: version)))
        store.start()
        #expect(await waitFor { store.connection == .connected(daemonVersion: "test") })
        let draft = AddProjectDraft(
            store: store, hostName: "This Mac", isLocal: true, placement: ProjectPlacement(store: store) { nil }, address: "acme/widgets",
            isShown: { _ in true }, added: { _, _ in }, addedUnseen: { _, _ in }, failedUnseen: { _ in })
        #expect(draft.tabs == tabs && draft.tab == (tabs.contains(.clone) ? .clone : .folder))
        await store.stop()
    }
}
