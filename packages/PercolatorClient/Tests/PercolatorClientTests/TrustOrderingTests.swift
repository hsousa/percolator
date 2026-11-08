import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// Answers the first `project.trust` only when released, so a later request can overtake it.
private final class OvertakenLink: DaemonLink, Sendable {
    let welcome: Welcome
    let events = AsyncStream<SequencedEvent>.makeStream().stream
    private struct State {
        var trustCalls = 0
        var gate: CheckedContinuation<Void, Never>?
        var released = false
    }
    private let state = Mutex(State())

    init(welcome: Welcome) { self.welcome = welcome }

    var trustCalls: Int { state.withLock { $0.trustCalls } }

    func release() {
        let gate = state.withLock { state -> CheckedContinuation<Void, Never>? in
            state.released = true
            defer { state.gate = nil }
            return state.gate
        }
        gate?.resume()
    }

    func request(_ request: Request) async throws -> Response {
        switch request {
        case .projectSetTrust:
            return .project(TrustCenterTests.project)
        case .projectTrust:
            let first = state.withLock { state -> Bool in
                state.trustCalls += 1
                return state.trustCalls == 1
            }
            guard first else { return .projectTrust(TrustCenterTests.status(.trusted)) }
            await withCheckedContinuation { continuation in
                let resumeNow = state.withLock { state -> Bool in
                    if state.released { return true }
                    state.gate = continuation
                    return false
                }
                if resumeNow { continuation.resume() }
            }
            return .projectTrust(TrustCenterTests.status(.untrusted))
        default:
            return .accepted
        }
    }

    func close() async {}
}

private struct OneLinkConnector: DaemonConnecting {
    let link: OvertakenLink
    func connect() async throws -> any DaemonLink { link }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct TrustOrderingTests {
    private func make() async -> (TrustCenter, DaemonStore, OvertakenLink) {
        let link = OvertakenLink(welcome: Fixtures.welcome(projects: [TrustCenterTests.project], seq: 1))
        let store = DaemonStore(connector: OneLinkConnector(link: link))
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return (TrustCenter(store: store), store, link)
    }

    @Test(.timeLimit(.minutes(1)))
    func anOlderRefreshAnsweringLateDoesNotOverwriteANewerOne() async {
        let (trust, store, link) = await make()
        let id = TrustCenterTests.project.id
        let slow = Task { await trust.refresh(id) }
        while link.trustCalls < 1 { await Task.yield() }
        await trust.refresh(id)
        #expect(trust.isTrusted(id))
        link.release()
        await slow.value
        #expect(trust.isTrusted(id))
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aRefreshStartedBeforeAnApprovalCannotUndoIt() async throws {
        let (trust, store, link) = await make()
        let id = TrustCenterTests.project.id
        let slow = Task { await trust.refresh(id) }
        while link.trustCalls < 1 { await Task.yield() }
        _ = try await trust.approve(TrustCenterTests.status(.untrusted, hash: "seen"))
        #expect(trust.isTrusted(id))
        link.release()
        await slow.value
        #expect(trust.isTrusted(id))
        await store.stop()
    }
}
