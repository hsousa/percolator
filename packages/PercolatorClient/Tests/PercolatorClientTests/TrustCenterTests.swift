import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct TrustCenterTests {
    nonisolated static let project = Fixtures.project()
    nonisolated static func status(_ state: TrustState, hash: String? = "h1") -> ProjectTrustStatus {
        ProjectTrustStatus(
            projectID: project.id, state: state, hash: hash,
            items: [TrustItem(file: ".percolator.json", key: "terminals.build.command", value: "make")]
        )
    }

    private func make(
        trust: @escaping @Sendable (Request) -> Response
    ) async -> (TrustCenter, DaemonStore, ScriptedLink) {
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [Self.project], seq: 1), responder: trust)
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return (TrustCenter(store: store), store, link)
    }

    @Test(.timeLimit(.minutes(1)))
    func refreshRecordsTheDaemonsStatusAndMapsStatesToReview() async {
        let (trust, store, _) = await make { _ in .projectTrust(Self.status(.untrusted)) }
        await trust.refresh(Self.project.id)
        #expect(trust.status(for: Self.project.id) == Self.status(.untrusted))
        #expect(trust.needsReview(Self.project.id))
        #expect(!trust.isTrusted(Self.project.id))
        await store.stop()
    }

    @Test(arguments: [
        (TrustState.noCommands, false, false), (.untrusted, true, false), (.changed, true, false),
        (.trusted, false, true)
    ])
    func reviewAndTrustedFollowTheState(state: TrustState, review: Bool, trusted: Bool) async {
        let (trust, store, _) = await make { _ in .projectTrust(Self.status(state)) }
        await trust.refresh(Self.project.id)
        #expect(trust.needsReview(Self.project.id) == review)
        #expect(trust.isTrusted(Self.project.id) == trusted)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aFailedRefreshKeepsThePreviousStatus() async {
        let calls = CallCounter()
        let (trust, store, _) = await make { request in
            if case .deviceList = request { return .devices([]) } // the connect-time refresh isn't a trust call
            if case .remoteStatus = request { return .remoteStatus(RemoteStatus(enabled: false, listening: [], connections: 0)) }
            calls.increment()
            return calls.value == 1
                ? .projectTrust(Self.status(.untrusted))
                : .failure(ProtocolError(code: .internalError, message: "boom"))
        }
        await trust.refresh(Self.project.id)
        await trust.refresh(Self.project.id)
        #expect(trust.status(for: Self.project.id) == Self.status(.untrusted))
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func approvingSendsTheHashThePersonSawThenRefreshes() async throws {
        let (trust, store, link) = await make { request in
            switch request {
            case .projectSetTrust: .project(Self.project)
            default: .projectTrust(Self.status(.trusted))
            }
        }
        let outcome = try await trust.approve(Self.status(.untrusted, hash: "seen"))
        #expect(outcome == .approved)
        #expect(link.requests.contains(.projectSetTrust(SetTrustParams(projectID: Self.project.id, hash: "seen"))))
        #expect(trust.isTrusted(Self.project.id))
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aStaleHashIsReportedAndTheNewStatusIsLoaded() async throws {
        let (trust, store, _) = await make { request in
            switch request {
            case .projectSetTrust:
                .failure(ProtocolError(code: .invalidRequest, message: "changed since they were shown"))
            default: .projectTrust(Self.status(.changed, hash: "new"))
            }
        }
        let outcome = try await trust.approve(Self.status(.untrusted, hash: "seen"))
        #expect(outcome == .changedSinceShown)
        #expect(trust.status(for: Self.project.id)?.hash == "new")
        #expect(trust.needsReview(Self.project.id))
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func anInvalidRequestWithTheSameHashIsSurfacedAsAnError() async {
        let (trust, store, _) = await make { request in
            switch request {
            case .projectSetTrust:
                .failure(ProtocolError(code: .invalidRequest, message: "bad request"))
            default: .projectTrust(Self.status(.untrusted, hash: "seen"))
            }
        }
        await #expect(throws: ProtocolError.self) {
            _ = try await trust.approve(Self.status(.untrusted, hash: "seen"))
        }
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func approvingNothingThrowsWithoutAskingTheDaemon() async {
        let (trust, store, link) = await make { _ in .accepted }
        await #expect(throws: TrustCenter.Failure.nothingToApprove) {
            _ = try await trust.approve(Self.status(.noCommands, hash: nil))
        }
        #expect(link.intents.isEmpty)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func revokingSendsANilHash() async throws {
        let (trust, store, link) = await make { request in
            switch request {
            case .projectSetTrust: .project(Self.project)
            default: .projectTrust(Self.status(.untrusted))
            }
        }
        try await trust.revoke(Self.project.id)
        #expect(link.requests.contains(.projectSetTrust(SetTrustParams(projectID: Self.project.id, hash: nil))))
        #expect(trust.needsReview(Self.project.id))
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aFileIsFetchedFromTheDaemonOnDemand() async throws {
        let answer = TrustFile(file: ".mcp.json", current: TrustFileVersion(exists: true, text: "{}"), approved: .absent)
        let (trust, store, link) = await make { request in
            if case .projectTrustFile = request { return .trustFile(answer) }
            return .projectTrust(Self.status(.changed))
        }
        #expect(try await trust.file(".mcp.json", of: Self.project.id) == answer)
        #expect(link.requests.contains(.projectTrustFile(TrustFileParams(projectID: Self.project.id, file: ".mcp.json"))))
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aRefusedFileReadThrowsTheDaemonsError() async {
        let (trust, store, _) = await make { request in
            if case .projectTrustFile = request { return .failure(ProtocolError(code: .invalidRequest, message: "no")) }
            return .projectTrust(Self.status(.changed))
        }
        await #expect(throws: ProtocolError.self) { try await trust.file(".percolator.json", of: Self.project.id) }
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnexpectedAnswerToAFileReadThrows() async {
        let (trust, store, _) = await make { _ in .projectTrust(Self.status(.changed)) }
        await #expect(throws: ClientError.self) { try await trust.file(".mcp.json", of: Self.project.id) }
        await store.stop()
    }

    // MARK: Session scopes (#1271)

    nonisolated static let session = SessionID(host: project.id.host, local: "s1")
    nonisolated static var scope: TrustScope { TrustScope(projectID: project.id, sessionID: session) }

    /// A session's status is asked for its workspace and kept apart from the project root's.
    @Test(.timeLimit(.minutes(1)))
    func aSessionScopeAsksForItsWorkspaceAndIsKeptApart() async {
        let (trust, store, link) = await make { request in
            if case .projectTrust(let target) = request, target.sessionID != nil { return .projectTrust(Self.status(.untrusted, hash: "ws")) }
            return .projectTrust(Self.status(.noCommands, hash: nil))
        }
        await trust.refresh(Self.project.id)
        await trust.refresh(Self.scope)
        #expect(link.requests.contains(.projectTrust(ProjectTrustTarget(projectID: Self.project.id, sessionID: Self.session))))
        #expect(!trust.needsReview(Self.project.id))
        #expect(trust.needsReview(Self.scope))
        #expect(trust.status(for: Self.scope)?.hash == "ws")
        await store.stop()
    }

    /// Approving a session's review names its session, then refreshes the root's and the session's statuses.
    @Test(.timeLimit(.minutes(1)))
    func approvingForASessionSendsItAndRefreshesEveryScopeOfTheProject() async throws {
        let approved = CallCounter()
        let (trust, store, link) = await make { request in
            switch request {
            case .projectSetTrust:
                approved.increment()
                return .project(Self.project)
            default: return .projectTrust(Self.status(approved.value > 0 ? .trusted : .untrusted, hash: "ws"))
            }
        }
        await trust.refresh(Self.project.id)
        await trust.refresh(Self.scope)
        let outcome = try await trust.approve(Self.status(.untrusted, hash: "ws"), session: Self.session)
        #expect(outcome == .approved)
        #expect(link.requests.contains(.projectSetTrust(SetTrustParams(projectID: Self.project.id, hash: "ws", sessionID: Self.session))))
        #expect(trust.status(for: Self.scope)?.state == .trusted)
        #expect(trust.isTrusted(Self.project.id))
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aSessionsFileIsReadFromItsWorkspace() async throws {
        let answer = TrustFile(file: ".mcp.json", current: TrustFileVersion(exists: true, text: "{}"), approved: nil)
        let (trust, store, link) = await make { request in
            if case .projectTrustFile = request { return .trustFile(answer) }
            return .projectTrust(Self.status(.changed))
        }
        #expect(try await trust.file(".mcp.json", of: Self.project.id, session: Self.session) == answer)
        #expect(link.requests.contains(.projectTrustFile(TrustFileParams(projectID: Self.project.id, file: ".mcp.json", sessionID: Self.session))))
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aRemovedProjectForgetsItsSessionScopes() async {
        let (trust, store, _) = await make { _ in .projectTrust(Self.status(.untrusted)) }
        await trust.refresh(Self.scope)
        trust.forget(Self.project.id)
        #expect(trust.status(for: Self.scope) == nil)
        await store.stop()
    }

    /// Connecting or the window turning active re-reads every session scope shown so far, not only the projects.
    @Test(.timeLimit(.minutes(1)))
    func refreshAllReReadsTheSessionScopes() async {
        let approved = CallCounter()
        let (trust, store, _) = await make { request in
            if case .projectTrust(let target) = request, target.sessionID != nil {
                approved.increment()
                return .projectTrust(Self.status(approved.value > 1 ? .trusted : .untrusted, hash: "ws"))
            }
            return .projectTrust(Self.status(.noCommands, hash: nil))
        }
        await trust.refresh(Self.scope)
        #expect(trust.needsReview(Self.scope))
        await trust.refreshAll()
        #expect(trust.status(for: Self.scope)?.state == .trusted)
        await store.stop()
    }
}
