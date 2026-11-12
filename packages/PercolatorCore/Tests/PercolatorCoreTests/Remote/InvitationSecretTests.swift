import CryptoKit
import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// `RemoteStatus.invitation` carries the link's secret (#514): while the person-only gate is on, only the person (a
/// ticket-verified local connection or a paired device) gets it, in `remote.status`/`remote.configure` answers and the
/// `remote.status` event. With the gate off every client keeps today's authority and sees it.
@Suite(.serialized, .timeLimit(.minutes(1))) struct InvitationSecretTests {
    typealias FakeVerifier = PersonConnectionTests.FakeVerifier

    static let ticket = PersonConnectionTests.ticket
    static let marker = Project(
        id: ProjectID(host: HostID(rawValue: "t"), local: "marker"), name: "marker", path: "/marker", isGitRepository: false
    )

    struct Rig {
        let f: RemoteFixture
        let remote: Peer
        let person: Peer
        let stranger: Peer

        init(enforcing: Bool) async throws {
            let persons = PersonConnections(verifier: FakeVerifier([InvitationSecretTests.ticket]))
            f = try await RemoteFixture(persons: persons)
            if enforcing {
                let hub = f.hub
                await persons.enforce(approvals: PersonApprovals(publish: { _ = hub.publish($0) }), paired: { true })
            }
            let key = Curve25519.KeyAgreement.PrivateKey()
            try await f.pair(key)
            (remote, _, _) = try await f.remoteClient(key: key)
            try await remote.hello()
            person = Self.adopt(f)
            try await person.hello(personTicket: InvitationSecretTests.ticket)
            stranger = Self.adopt(f)
            try await stranger.hello()
            #expect(await persons.count == 1)
        }

        static func adopt(_ f: RemoteFixture) -> Peer {
            let (client, served) = LoopbackTransport.pair()
            f.server.adopt(served)
            return Peer(client)
        }

        var everyone: [Peer] { [remote, person, stranger] }
    }

    /// The `remote.status` events `peer` got before the marker project.
    func statusesUntilMarker(_ peer: Peer) async throws -> [RemoteStatus] {
        var statuses: [RemoteStatus] = []
        while true {
            switch try await peer.event(includingStatus: true, includingDevices: false) {
            case .remoteStatusUpdated(let status): statuses.append(status)
            case .projectUpserted(let project) where project.id == Self.marker.id: return statuses
            default: continue
            }
        }
    }

    /// The id of the next `person.approval` `peer` gets.
    func nextApproval(_ peer: Peer) async throws -> String {
        while true {
            if case .personApprovalRequested(let request) = try await peer.event(includingDevices: false) { return request.id }
        }
    }

    /// The status answering request `id`, skipping events.
    func answer(_ peer: Peer, to id: UInt64) async throws -> RemoteStatus? {
        while let envelope = await peer.next() {
            guard case let .response(answered, response) = envelope, answered == id else { continue }
            guard case .remoteStatus(let status) = response else { return nil }
            return status
        }
        return nil
    }

    func answeredStatus(_ peer: Peer, _ request: Request) async throws -> RemoteStatus? {
        guard case .remoteStatus(let status) = try await peer.request(request) else { return nil }
        return status
    }

    @Test func withTheGateOnOnlyThePersonGetsTheOpenInvitation() async throws {
        let rig = try await Rig(enforcing: true)
        let (invitation, _) = try await rig.f.invite()
        await rig.f.store.publishNotice(.projectUpserted(Self.marker))
        for peer in [rig.remote, rig.person] {
            #expect(try await statusesUntilMarker(peer).last?.invitation?.link == invitation.link)
            #expect(try await answeredStatus(peer, .remoteStatus)?.invitation?.link == invitation.link)
        }
        let strangerSaw = try await statusesUntilMarker(rig.stranger)
        #expect(!strangerSaw.isEmpty && strangerSaw.allSatisfy { $0.invitation == nil })
        let strangerStatus = try #require(try await answeredStatus(rig.stranger, .remoteStatus))
        #expect(strangerStatus.invitation == nil && strangerStatus.enabled)
        // `remote.configure` answers a status too (an unchanged one keeps the invitation); the stranger's waits for the
        // person's approval.
        let configure = Request.remoteConfigure(RemoteConfigureParams(invitationOnly: false))
        let sent = try await rig.stranger.send(configure)
        let approval = try await nextApproval(rig.person)
        #expect(try await rig.person.request(.personApprovalAnswer(PersonApprovalAnswerParams(id: approval, allow: true))) == .accepted)
        let configured = try #require(try await answer(rig.stranger, to: sent))
        #expect(configured.invitation == nil && configured.enabled)
        #expect(await rig.f.remote.status().invitation?.link == invitation.link)
        #expect(try await answeredStatus(rig.person, configure)?.invitation?.link == invitation.link)

        // Cancelled: nobody sees one.
        guard case .accepted = await rig.f.remote.handle(.invitationCancel(id: invitation.id)) else {
            Issue.record("cancel refused"); await rig.f.finish(); return
        }
        await rig.f.store.publishNotice(.projectUpserted(Self.marker))
        for peer in rig.everyone {
            #expect(try await statusesUntilMarker(peer).last?.invitation == nil)
            #expect(try await answeredStatus(peer, .remoteStatus)?.invitation == nil)
        }
        await rig.f.finish()
    }

    @Test func withTheGateOffEveryClientGetsTheOpenInvitation() async throws {
        let rig = try await Rig(enforcing: false)
        let (invitation, _) = try await rig.f.invite()
        await rig.f.store.publishNotice(.projectUpserted(Self.marker))
        for peer in rig.everyone {
            #expect(try await statusesUntilMarker(peer).last?.invitation?.link == invitation.link)
            #expect(try await answeredStatus(peer, .remoteStatus)?.invitation?.link == invitation.link)
        }
        await rig.f.finish()
    }

    /// A tool connection never gets it, gate or not; a remote one always does.
    @Test func hidingFollowsTheConnection() async throws {
        let persons = PersonConnections(verifier: FakeVerifier([]))
        let anyone = UUID()
        #expect(await DaemonServer.hidesInvitation(remote: false, scoped: true, connection: anyone, persons: nil))
        #expect(await !DaemonServer.hidesInvitation(remote: true, scoped: false, connection: anyone, persons: persons))
        #expect(await !DaemonServer.hidesInvitation(remote: false, scoped: false, connection: anyone, persons: nil))
        #expect(await !DaemonServer.hidesInvitation(remote: false, scoped: false, connection: anyone, persons: persons))
        await persons.enforce(approvals: PersonApprovals(publish: { _ in }), paired: { false })
        #expect(await DaemonServer.hidesInvitation(remote: false, scoped: false, connection: anyone, persons: persons))
    }

    @Test func withoutInvitationStripsOnlyAStatusCarryingOne() {
        let invitation = Invitation(id: "i", link: "percolator://pair?t=secret", urls: ["wss://h"], hostKey: "k", expiresAt: Date())
        let status = RemoteStatus(enabled: true, listening: [], connections: 0, invitation: invitation)
        var stripped = status
        stripped.invitation = nil
        #expect(DaemonServer.withoutInvitation(.remoteStatusUpdated(status)) == .remoteStatusUpdated(stripped))
        #expect(DaemonServer.withoutInvitation(Response.remoteStatus(status)) == .remoteStatus(stripped))
        #expect(DaemonServer.withoutInvitation(Response.invitation(invitation)) == nil)
        #expect(DaemonServer.withoutInvitation(.projectUpserted(Self.marker)) == nil)
        #expect(DaemonServer.withoutInvitation(.remoteStatusUpdated(stripped)) == nil)
        #expect(DaemonServer.withoutInvitation(Response.remoteStatus(stripped)) == nil)
    }
}
