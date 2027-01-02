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
        /// `project.create` is answered once this opens.
        let gate = Gate()

        init(protocolVersion: Int = ProtocolVersion.current) {
            welcome = Welcome(
                protocolVersion: protocolVersion, daemonVersion: "test", hostID: AddProjectStoreTests.host, snapshot: Snapshot(projects: [], sessions: []), seq: 0)
            (events, continuation) = AsyncStream.makeStream(of: SequencedEvent.self)
        }

        func emit(_ event: Event) { continuation.yield(SequencedEvent(seq: seq.withLock { $0 += 1; return $0 }, event: event)) }

        func request(_ request: Request) async throws -> Response {
            if case .projectCreate = request { await gate.wait() }
            return switch request {
            case .hostBrowse: .hostDirectory(HostDirectory(path: "/h/Code", home: "/h", parent: "/h", entries: [], places: [], projectFolders: []))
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
        let link = Link()
        let store: DaemonStore
        private(set) var draft: AddProjectDraft?
        var isShown = true
        var heard: [String] = []

        init() { store = DaemonStore(connector: Connector(link: link)) }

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
