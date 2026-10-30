import Foundation
import Testing
@testable import PercolatorProtocol

@Suite struct DefaultAccountWireTests {
    func roundTrip(_ envelope: Envelope) throws -> Envelope {
        try PercolatorJSON.decoder().decode(Envelope.self, from: PercolatorJSON.encoder().encode(envelope))
    }

    @Test func setDefaultRequestRoundTripsWithAnAccount() throws {
        let envelope = Envelope.request(id: 1, .accountSetDefault(SetDefaultAccountParams(accountID: "work")))
        #expect(try roundTrip(envelope) == envelope)
    }

    @Test func setDefaultRequestRoundTripsWithNil() throws {
        let envelope = Envelope.request(id: 1, .accountSetDefault(SetDefaultAccountParams(accountID: nil)))
        let decoded = try roundTrip(envelope)
        #expect(decoded == envelope)
        guard case .request(_, .accountSetDefault(let params)) = decoded else {
            Issue.record("expected account.setDefault")
            return
        }
        #expect(params.accountID == nil)
    }

    @Test func setDefaultParamsWithoutAccountDecodeNil() throws {
        let params = try PercolatorJSON.decoder().decode(SetDefaultAccountParams.self, from: Data("{}".utf8))
        #expect(params.accountID == nil)
    }

    @Test func requestUsesTheDocumentedMethod() {
        #expect(Request.accountSetDefault(SetDefaultAccountParams(accountID: nil)).method == "account.setDefault")
    }

    @Test func defaultAccountResultRoundTrips() throws {
        for id: AccountID? in ["work", nil] {
            let envelope = Envelope.response(id: 1, .defaultAccount(DefaultAccount(accountID: id)))
            #expect(try roundTrip(envelope) == envelope)
        }
    }

    @Test func defaultAccountEventRoundTrips() throws {
        for id: AccountID? in ["work", nil] {
            let envelope = Envelope.event(SequencedEvent(seq: 1, event: .accountsDefault(DefaultAccount(accountID: id))))
            #expect(try roundTrip(envelope) == envelope)
        }
    }

    @Test func snapshotWithoutDefaultAccountIDDecodesNil() throws {
        let snapshot = try PercolatorJSON.decoder().decode(Snapshot.self, from: Data(#"{"projects":[],"sessions":[]}"#.utf8))
        #expect(snapshot.defaultAccountID == nil)
    }

    @Test func snapshotDefaultAccountIDRoundTrips() throws {
        let snapshot = Snapshot(projects: [], sessions: [], defaultAccountID: "work")
        let decoded = try PercolatorJSON.decoder().decode(Snapshot.self, from: PercolatorJSON.encoder().encode(snapshot))
        #expect(decoded == snapshot)
        #expect(decoded.defaultAccountID == "work")
    }

    @Test func snapshotDecodesDefaultAccountIDFromJSON() throws {
        let json = #"{"projects":[],"sessions":[],"defaultAccountID":"work"}"#
        let snapshot = try PercolatorJSON.decoder().decode(Snapshot.self, from: Data(json.utf8))
        #expect(snapshot.defaultAccountID == "work")
    }

    @Test func snapshotWithNilDefaultAccountIDRoundTripsAsNil() throws {
        let snapshot = Snapshot(projects: [], sessions: [])
        let decoded = try PercolatorJSON.decoder().decode(Snapshot.self, from: PercolatorJSON.encoder().encode(snapshot))
        #expect(decoded.defaultAccountID == nil)
    }
}
