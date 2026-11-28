import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// The store's mirror of the host's UI-test VM images (#1045): Welcome and `vmImage.updated` only; the requests'
/// answers repeat what the events say and may arrive after a newer one.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DaemonStoreVMImageTests {
    private static let ready = VMImageState(tart: true, images: [VMImage(build: "27A1", name: "n", sizeBytes: 1)], currentBuild: "27A1")

    private static func welcome(_ state: VMImageState?) -> Welcome {
        Welcome(
            protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: Fixtures.host,
            snapshot: Snapshot(projects: [], sessions: [], vmImage: state), seq: 0)
    }

    private func connected(
        _ link: ScriptedLink, _ connector: ScriptedConnector = ScriptedConnector(), gate: SleepGate = SleepGate()
    ) async -> DaemonStore {
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: gate.sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return store
    }

    @Test func theWelcomeSeedsItAndTheEventReplacesIt() async {
        let link = ScriptedLink(welcome: Self.welcome(Self.ready))
        let store = await connected(link)
        #expect(store.vmImage == Self.ready)
        link.emit(1, .vmImageUpdated(VMImageState(tart: false)))
        await waitUntil { store.vmImage == VMImageState(tart: false) }
        #expect(store.vmImage == VMImageState(tart: false))
        await store.stop()
    }

    @Test func eachActionSendsItsRequestAndLeavesTheStateToEvents() async throws {
        let link = ScriptedLink(welcome: Self.welcome(Self.ready), responder: { _ in .vmImage(VMImageState(tart: false)) })
        let store = await connected(link)
        try await store.refreshVMImage()
        try await store.setUpVMImage()
        try await store.setUpVMImage(xcode: "27D5", source: "r:27.1", update: true)
        try await store.cancelVMImageSetup()
        try await store.deleteVMImage(build: "27A1")
        let sent = link.intents.filter { $0.method.hasPrefix("vmImage.") }
        #expect(sent == [
            .vmImageStatus, .vmImageSetup(VMImageSetupParams()),
            .vmImageSetup(VMImageSetupParams(xcode: "27D5", source: "r:27.1", update: true)), .vmImageCancel,
            .vmImageDelete(VMImageDeleteParams(build: "27A1")),
        ])
        #expect(store.vmImage == Self.ready)
        await store.stop()
    }

    @Test func aRefusalIsThrown() async {
        let link = ScriptedLink(welcome: Self.welcome(nil), responder: { _ in
            .failure(ProtocolError(code: .invalidRequest, message: "VM images aren't available"))
        })
        let store = await connected(link)
        await #expect(throws: ProtocolError.self) { try await store.refreshVMImage() }
        #expect(store.vmImage == nil)
        await store.stop()
    }

    /// #534: a remote host's strings are cleaned as they reach the store.
    @Test func aRemoteHostsStringsAreCleaned() {
        let dirty = "a\u{202E}b"
        let state = VMImageState(
            images: [VMImage(build: dirty, name: dirty, sizeBytes: 1)], currentBuild: dirty,
            setup: VMImageProgress(step: dirty, percent: 3), failure: dirty)
        let clean = VMImageState(
            images: [VMImage(build: "ab", name: "ab", sizeBytes: 1)], currentBuild: "ab",
            setup: VMImageProgress(step: "ab", percent: 3), failure: "ab")
        #expect(RemoteNames.clean(Self.welcome(state)).snapshot.vmImage == clean)
        #expect(RemoteNames.clean(Event.vmImageUpdated(state)) == .vmImageUpdated(clean))
    }

    @Test func aReconnectTakesTheNewWelcomes() async {
        let first = ScriptedLink(welcome: Self.welcome(Self.ready))
        let connector = ScriptedConnector()
        let gate = SleepGate()
        connector.enqueue(first)
        connector.enqueue(ScriptedLink(welcome: Self.welcome(nil)))
        let store = DaemonStore(connector: connector, sleep: gate.sleeper)
        store.start()
        await waitUntil { store.vmImage != nil }
        first.drop()
        await waitUntil { store.connection == .reconnecting(attempt: 1) }
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        #expect(store.vmImage == nil)
        await store.stop()
    }
}
