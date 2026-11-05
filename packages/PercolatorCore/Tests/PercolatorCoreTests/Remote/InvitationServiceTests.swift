import CryptoKit
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct InvitationServiceTests {
    private let project = Project(id: ProjectID(host: HostID(rawValue: "t"), local: "p"), name: "p", path: "/p", isGitRepository: false)

    private func failure(_ response: Response?) -> ProtocolError? {
        if case .failure(let error)? = response { error } else { nil }
    }

    @Test func createWhenEnabledAndBoundAnswersAnInvitation() async throws {
        let f = try await RemoteFixture()
        let (invitation, link) = try await f.invite()
        #expect(link.hostKey == f.hostKey.publicKey.rawRepresentation)
        #expect(link.urls == ["ws://127.0.0.1:7777"])
        #expect(await f.remote.status().invitation == invitation)
        await f.finish()
    }

    @Test func createRefusedWhenRemoteIsOff() async throws {
        let f = try await RemoteFixture(enabled: false)
        let error = failure(await f.remote.handle(.invitationCreate))
        #expect(error?.code == .remoteUnavailable)
        #expect(error?.message.contains("off") == true)
        await f.finish()
    }

    @Test func createRefusedWithNoBoundAddress() async throws {
        let f = try await RemoteFixture(listening: nil)
        #expect(failure(await f.remote.handle(.invitationCreate))?.code == .remoteUnavailable)
        await f.remote.recordListener(listening: [], failure: "cannot listen on 10.0.0.1", sequence: 1)
        let error = failure(await f.remote.handle(.invitationCreate))
        #expect(error?.code == .remoteUnavailable)
        #expect(error?.message.contains("cannot listen on 10.0.0.1") == true)
        #expect(await f.remote.invitations?.open == nil)
        await f.finish()
    }

    @Test func wildcardBindWithNoInterfacesIsUnavailable() async throws {
        let f = try await RemoteFixture(listening: ["0.0.0.0:7777"])
        let error = failure(await f.remote.handle(.invitationCreate))
        #expect(error?.code == .remoteUnavailable)
        #expect(error?.message == "No address to put in an invitation.")
        #expect(await f.remote.invitations?.open == nil)
        await f.finish()
    }

    @Test func wildcardBindExpandsToTheInterfaceAddresses() async throws {
        let f = try await RemoteFixture(listening: ["0.0.0.0:7777"], interfaceAddresses: { ["192.168.1.5"] })
        let (_, link) = try await f.invite()
        #expect(link.urls == ["ws://192.168.1.5:7777"])
        await f.finish()
    }

    @Test func startupFailureRefusesWithItsReason() async throws {
        let f = try await RemoteFixture(startupFailure: "boom", withHostKey: false)
        let error = failure(await f.remote.handle(.invitationCreate))
        #expect(error?.code == .remoteUnavailable)
        #expect(error?.message.contains("boom") == true)
        await f.finish()
    }

    @Test func missingHostKeyRefuses() async throws {
        let f = try await RemoteFixture(withHostKey: false)
        #expect(failure(await f.remote.handle(.invitationCreate))?.code == .remoteUnavailable)
        await f.finish()
    }

    @Test func createAfterShutdownFailsWithAnErrorNotACrash() async throws {
        let f = try await RemoteFixture()
        await f.remote.shutdown()
        #expect(failure(await f.remote.handle(.invitationCreate))?.code == .internalError)
        await f.finish()
    }

    @Test func remoteInvitationCreateBeforeHelloIsRefused() async throws {
        let f = try await RemoteFixture()
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (peer, _, _) = try await f.remoteClient(key: key)
        let response = try await peer.request(.invitationCreate)
        guard case .failure(let error) = response else { Issue.record("expected a failure, got \(response)"); return }
        #expect(error.code == .invalidRequest)
        #expect(error.message == "hello required")
        #expect(await f.remote.invitations?.open == nil)
        await f.finish()
    }

    @Test func cancelAnswersAcceptedThenNotFoundForAStaleId() async throws {
        let f = try await RemoteFixture()
        let (invitation, _) = try await f.invite()
        #expect(await f.remote.handle(.invitationCancel(id: invitation.id)) == .accepted)
        #expect(failure(await f.remote.handle(.invitationCancel(id: invitation.id)))?.code == .notFound)
        #expect(failure(await f.remote.handle(.invitationCancel(id: "nope")))?.code == .notFound)
        await f.finish()
    }

    @Test func localConnectionCreatesAndCancelsOverTheWire() async throws {
        let f = try await RemoteFixture()
        let local = try await f.local()
        guard case .invitation(let invitation) = try await local.request(.invitationCreate) else { Issue.record("expected an invitation"); return }
        guard case .remoteStatus(let status) = try await local.request(.remoteStatus) else { Issue.record("expected a status"); return }
        #expect(status.invitation == invitation)
        #expect(try await local.request(.invitationCancel(id: invitation.id)) == .accepted)
        await f.finish()
    }

    @Test func remoteCallerCreatesAndCancelsInvitations() async throws {
        let f = try await RemoteFixture()
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (remote, _, _) = try await f.remoteClient(key: key)
        try await remote.hello()
        guard case .invitation(let invitation) = try await remote.request(.invitationCreate) else { Issue.record("expected an invitation"); return }
        #expect(await f.remote.invitations?.open?.id == invitation.id)
        #expect(try await remote.request(.invitationCancel(id: invitation.id)) == .accepted)
        #expect(await f.remote.invitations?.open == nil)
        let methods = await f.handler.methods
        #expect(methods.contains("invitation.create") && methods.contains("invitation.cancel"))
        await f.finish()
    }

    @Test func remoteStatusShowsTheInvitationToRemoteCallers() async throws {
        for only in [false, true] {
            let f = try await RemoteFixture(invitationOnly: only)
            let key = Curve25519.KeyAgreement.PrivateKey()
            try await f.pair(key)
            let (invitation, _) = try await f.invite()
            let local = try await f.local()
            let (remote, _, _) = try await f.remoteClient(key: key)
            try await remote.hello()
            guard case .remoteStatus(let localStatus) = try await local.request(.remoteStatus),
                  case .remoteStatus(let remoteStatus) = try await remote.request(.remoteStatus)
            else { Issue.record("expected statuses"); return }
            #expect(localStatus.invitation == invitation)
            #expect(remoteStatus.invitation == invitation)
            #expect(remoteStatus.invitationOnly == only)
            #expect(localStatus.invitationOnly == only)
            await f.finish()
        }
    }

    @Test func invitationResultReachesRemoteConnectionsToo() async throws {
        let f = try await RemoteFixture()
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (remote, _, _) = try await f.remoteClient(key: key)
        try await remote.hello()
        let local = try await f.local()
        let result = InvitationResult(id: "x", outcome: .expired)
        await f.store.publishNotice(.invitationResult(result))
        await f.store.publishNotice(.projectUpserted(project))
        #expect(try await remote.event() == .invitationResult(result))
        #expect(try await remote.event() == .projectUpserted(project))
        #expect(try await local.event() == .invitationResult(result))
        #expect(try await local.event() == .projectUpserted(project))
        #expect(!DaemonServer.isLocalOnly(.invitationResult(result)))
        // Cancelling through the service tells both peers.
        let (invitation, _) = try await f.invite()
        #expect(await f.remote.handle(.invitationCancel(id: invitation.id)) == .accepted)
        let cancelled = Event.invitationResult(InvitationResult(id: invitation.id, outcome: .cancelled))
        #expect(try await local.event() == cancelled)
        #expect(try await remote.event() == cancelled)
        await f.finish()
    }

    @Test func projectOrderEventIsNotLocalOnly() {
        let order = ProjectOrder(grouping: ProjectGrouping(groupByParent: true), ids: [])
        #expect(!DaemonServer.isLocalOnly(.projectsOrder(order)))
    }

    @Test func listenerStoppedCancelsTheOpenInvitation() async throws {
        let f = try await RemoteFixture()
        let local = try await f.local()
        let (invitation, _) = try await f.invite()
        await f.remote.listenerStopped()
        #expect(try await local.event() == .invitationResult(InvitationResult(id: invitation.id, outcome: .cancelled)))
        #expect(await f.remote.status().invitation == nil)
        await f.finish()
    }

    @Test func shutdownCancelsTheOpenInvitation() async throws {
        let f = try await RemoteFixture()
        let local = try await f.local()
        let (invitation, _) = try await f.invite()
        await f.remote.shutdown()
        #expect(try await local.event() == .invitationResult(InvitationResult(id: invitation.id, outcome: .cancelled)))
        await f.finish()
    }

    @Test func createReplacesThePreviousInvitation() async throws {
        let f = try await RemoteFixture()
        let local = try await f.local()
        let (first, _) = try await f.invite()
        let (second, _) = try await f.invite()
        #expect(first.id != second.id)
        #expect(try await local.event() == .invitationResult(InvitationResult(id: first.id, outcome: .cancelled)))
        #expect(await f.remote.status().invitation == second)
        await f.finish()
    }
}
