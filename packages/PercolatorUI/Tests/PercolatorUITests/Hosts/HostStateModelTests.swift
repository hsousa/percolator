import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@MainActor @Suite(.timeLimit(.minutes(1))) struct HostStateModelTests {
    typealias F = HostFixtures

    struct Case: Sendable, CustomTestStringConvertible {
        let status: RemoteHostStatus
        let connection: DaemonStore.Connection
        var hostIDConflict = false
        let expected: HostStateModel
        var testDescription: String { "\(status) / \(connection)\(hostIDConflict ? " / conflict" : "")" }
    }

    nonisolated static let pairing = PairingInfo(id: "p", code: "042137", deviceName: "Laptop", expiresAt: Date(timeIntervalSince1970: 0))
    nonisolated static let connected = DaemonStore.Connection.connected(daemonVersion: "1")

    nonisolated static let cases: [Case] = [
        Case(status: .connected, connection: connected, expected: .none),
        Case(status: .connected, connection: connected, hostIDConflict: true, expected: .hostIDConflict(name: "Studio")),
        // A `.connected` report whose store lost its link reads as offline (the store is reconnecting).
        Case(status: .connected, connection: .reconnecting(attempt: 3), expected: .offline(attempt: 3, name: "Studio")),
        Case(status: .connecting, connection: .connecting, expected: .offline(attempt: 0, name: "Studio")),
        Case(status: .connecting, connection: .reconnecting(attempt: 1), expected: .offline(attempt: 1, name: "Studio")),
        Case(status: .awaitingPairing(pairing), connection: .connecting, expected: .awaitingApproval(code: "042137", name: "Studio")),
        Case(
            status: .hostKeyChanged(expected: "old", actual: "new"), connection: .blocked(reason: "key"),
            expected: .hostKeyChanged(name: "Studio")
        ),
        Case(status: .pairingDenied, connection: .blocked(reason: "denied"), expected: .pairingDenied(name: "Studio")),
        Case(status: .pairingExpired, connection: .blocked(reason: "expired"), expected: .pairingExpired(name: "Studio")),
        Case(status: .pairingCodeMismatch, connection: .blocked(reason: "code"), expected: .codeMismatch(name: "Studio")),
        Case(status: .notAuthorized, connection: .blocked(reason: "no"), expected: .notAuthorized(name: "Studio")),
        Case(status: .versionMismatch, connection: .versionMismatch, expected: .versionMismatch(name: "Studio")),
        Case(status: .appOutdated, connection: .versionMismatch, expected: .appOutdated(name: "Studio")),
    ]

    @Test(arguments: cases)
    func everyStatusMapsToAState(_ c: Case) {
        #expect(HostStateModel.make(status: c.status, connection: c.connection, name: "Studio", hostIDConflict: c.hostIDConflict) == c.expected)
    }

    @Test func onlyAConnectedHostShowsItsContent() {
        #expect(!HostStateModel.none.replacesContent)
        #expect(!HostStateModel.hostIDConflict(name: "S").replacesContent)
        for state in Self.cases.map(\.expected) where state != .none && state != .hostIDConflict(name: "Studio") {
            #expect(state.replacesContent, "\(state)")
        }
    }

    @Test func shownContentStaysOnlyWhileTheFirstAttemptRuns() {
        let connecting = HostStateModel.offline(attempt: 0, name: "S")
        // Back from the background: the last-known content stays while the store dials.
        #expect(!connecting.replacesContent(showedContent: true, connection: .connecting))
        // Nothing shown yet: the state shows.
        #expect(connecting.replacesContent(showedContent: false, connection: .connecting))
        // A lost link's first redial (a kept link found dead on return, #1196) keeps it too.
        #expect(!HostStateModel.offline(attempt: 1, name: "S").replacesContent(showedContent: true, connection: .reconnecting(attempt: 1)))
        // The daemon quit, or a redial failed: the state (with Retry) replaces it.
        #expect(connecting.replacesContent(showedContent: true, connection: .stopped))
        #expect(HostStateModel.offline(attempt: 2, name: "S").replacesContent(showedContent: true, connection: .reconnecting(attempt: 2)))
        // A state the person must act on replaces it anyway.
        #expect(HostStateModel.hostKeyChanged(name: "S").replacesContent(showedContent: true, connection: .connecting))
        #expect(HostStateModel.awaitingApproval(code: "1", name: "S").replacesContent(showedContent: true, connection: .connecting))
        #expect(!HostStateModel.none.replacesContent(showedContent: false, connection: .connected(daemonVersion: "1")))
    }

    @Test func eachStateOffersTheActionsThatCanFixIt() {
        #expect(HostStateModel.offline(attempt: 2, name: "S").actions == [.retry, .edit, .remove])
        #expect(HostStateModel.awaitingApproval(code: "1", name: "S").actions == [.edit, .remove])
        #expect(HostStateModel.hostKeyChanged(name: "S").actions == [.retrust, .edit, .remove])
        for refused in [HostStateModel.pairingDenied(name: "S"), .pairingExpired(name: "S"), .codeMismatch(name: "S"), .notAuthorized(name: "S")] {
            #expect(refused.actions == [.retry, .edit, .remove], "\(refused)")
        }
        #expect(HostStateModel.versionMismatch(name: "S").actions == [.retry, .remove])
        #expect(HostStateModel.appOutdated(name: "S").actions == [.update, .retry, .remove])
        #expect(HostStateModel.none.actions.isEmpty)
        #expect(HostStateModel.hostIDConflict(name: "S").actions.isEmpty)
    }

    @Test func theCopyNamesTheHostAndShowsThePairingCode() {
        let awaiting = HostStateModel.awaitingApproval(code: "042137", name: "Studio")
        #expect(awaiting.detail(device: "Mac") == "Approve on Studio. Both screens must show the same code:")
        #expect(awaiting.code == "042137")
        #expect(HostStateModel.offline(attempt: 0, name: "Studio").code == nil)
        #expect(HostStateModel.versionMismatch(name: "Studio").title == "Update Percolator on Studio")
        // ADR 0036: the copy names the side to update.
        #expect(HostStateModel.appOutdated(name: "Studio").title == "Update Percolator to connect to Studio")
        #expect(HostStateModel.appOutdated(name: "Studio").detail(device: "iPhone")
            == "Studio runs a newer Percolator than this iPhone accepts. Update Percolator here; it reconnects by itself.")
        #expect(HostStateModel.versionMismatch(name: "Studio").detail(device: "iPhone")
            == "Studio runs an older Percolator than this iPhone accepts. Update it there; this iPhone reconnects by itself.")
        #expect(HostStateModel.hostKeyChanged(name: "Studio").title == "Host identity changed")
        #expect(HostStateModel.offline(attempt: 0, name: "Studio").title == "Connecting to Studio…")
        #expect(HostStateModel.offline(attempt: 0, name: "Studio").showsProgress)
        let reconnecting = HostStateModel.offline(attempt: 3, name: "Studio")
        #expect(reconnecting.title == "Studio is offline")
        #expect(reconnecting.detail(device: "Mac").contains("attempt 3"))
        #expect(reconnecting.showsProgress)
        #expect(!HostStateModel.pairingDenied(name: "Studio").showsProgress)
        for state in Self.cases.map(\.expected) where state != .none {
            #expect(!state.title.isEmpty && !state.detail(device: "Mac").isEmpty, "\(state)")
        }
    }

    @Test func aRemoteThatHasNotConnectedShowsItsState() throws {
        let hosts = F.hosts()
        let remote = try hosts.addHost(name: "Studio", url: F.url("studio"))
        #expect(HostStateModel(remote) == .offline(attempt: 0, name: "Studio"))
    }

    @Test func onlyATryAfterAFailureIsReconnecting() {
        #expect(!HostStateModel.offline(attempt: 0, name: "S").isReconnecting)
        #expect(HostStateModel.offline(attempt: 2, name: "S").isReconnecting)
        #expect(!HostStateModel.none.isReconnecting)
        #expect(!HostStateModel.notAuthorized(name: "S").isReconnecting)
    }

    @Test func thisMacNeverShowsAHostState() throws {
        let hosts = F.hosts()
        #expect(HostStateModel(try #require(hosts.local)) == .none)
    }

    /// The copy names the client by the word each app passes: the Mac app "Mac", the iOS app its device.
    @Test func theCopyNamesThisDeviceByTheWordGiven() {
        #expect(HostStateModel.notAuthorized(name: "Studio").detail(device: "iPhone") == "Studio refused this iPhone. Retry to pair again.")
        #expect(HostStateModel.pairingDenied(name: "Studio").detail(device: "Mac") == "Studio declined this Mac. Retry to ask again.")
        #expect(HostStateModel.hostKeyChanged(name: "Studio").detail(device: "iPad").contains("the one this iPad trusts"))
        #expect(HostStateModel.codeMismatch(name: "Studio").detail(device: "iPhone").contains("the one this iPhone showed"))
    }
}
