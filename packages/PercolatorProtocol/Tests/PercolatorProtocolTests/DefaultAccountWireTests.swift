import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct DefaultAccountWireTests {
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

    // MARK: Per-provider defaults (#221, joined v39)

    @Test func providerFieldsRoundTripOnTheRequestsAndTheResult() throws {
        let create = Envelope.request(id: 1, .accountCreate(AccountCreateParams(label: "Work", provider: "codex")))
        #expect(try roundTrip(create) == create)
        let setDefault = Envelope.request(id: 2, .accountSetDefault(SetDefaultAccountParams(accountID: "work", provider: "codex")))
        #expect(try roundTrip(setDefault) == setDefault)
        let result = Envelope.response(id: 3, .defaultAccount(DefaultAccount(accountID: nil, provider: "codex")))
        #expect(try roundTrip(result) == result)
        let event = Envelope.event(SequencedEvent(seq: 1, event: .accountsDefault(DefaultAccount(accountID: "work", provider: "codex"))))
        #expect(try roundTrip(event) == event)
    }

    @Test func oldParamsWithoutAProviderDecodeAsNilWhichIsClaude() throws {
        let decoder = PercolatorJSON.decoder()
        #expect(try decoder.decode(AccountCreateParams.self, from: Data(#"{"label":"Work"}"#.utf8)).provider == nil)
        #expect(try decoder.decode(SetDefaultAccountParams.self, from: Data(#"{"accountID":"work"}"#.utf8)).provider == nil)
        #expect(try decoder.decode(DefaultAccount.self, from: Data(#"{"accountID":"work"}"#.utf8)).provider == nil)
    }

    @Test func nilProvidersAreOmittedOnTheWire() throws {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        #expect(try keys(AccountCreateParams(label: "l")) == ["label"])
        #expect(try keys(SetDefaultAccountParams(accountID: "a")) == ["accountID"])
        #expect(try keys(AccountCreateParams(label: "l", provider: "codex")) == ["label", "provider"])
        #expect(try keys(SetDefaultAccountParams(accountID: "a", provider: "codex")) == ["accountID", "provider"])
        #expect(try keys(DefaultAccount(accountID: "a", provider: "codex")) == ["accountID", "provider"])
    }

    @Test func snapshotWithoutDefaultAccountIDsDecodesEmpty() throws {
        let snapshot = try PercolatorJSON.decoder().decode(
            Snapshot.self, from: Data(#"{"projects":[],"sessions":[],"defaultAccountID":"work"}"#.utf8)
        )
        #expect(snapshot.defaultAccountIDs.isEmpty)
        #expect(snapshot.defaultAccountID == "work")
    }

    @Test func snapshotDefaultAccountIDsRoundTripAsAnObjectKeyedByProvider() throws {
        let snapshot = Snapshot(
            projects: [], sessions: [], defaultAccountID: "work", defaultAccountIDs: [.claude: "work", "codex": "personal"]
        )
        let data = try PercolatorJSON.encoder().encode(snapshot)
        let decoded = try PercolatorJSON.decoder().decode(Snapshot.self, from: data)
        #expect(decoded == snapshot)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["defaultAccountIDs"] as? [String: String] == ["claude": "work", "codex": "personal"])
        #expect(object["defaultAccountID"] as? String == "work")
    }

    @Test func snapshotToleratesHostileProviderKeys() throws {
        let json = #"{"projects":[],"sessions":[],"defaultAccountIDs":{"":"x","weird key \u0000":"y","claude":"z"}}"#
        let snapshot = try PercolatorJSON.decoder().decode(Snapshot.self, from: Data(json.utf8))
        #expect(snapshot.defaultAccountIDs[.claude] == "z")
        #expect(snapshot.defaultAccountIDs.count == 3)
    }

    @Test func snapshotRejectsAWronglyTypedDefaultAccountIDs() {
        let json = #"{"projects":[],"sessions":[],"defaultAccountIDs":["claude","work"]}"#
        #expect(throws: (any Error).self) { try PercolatorJSON.decoder().decode(Snapshot.self, from: Data(json.utf8)) }
    }
}
