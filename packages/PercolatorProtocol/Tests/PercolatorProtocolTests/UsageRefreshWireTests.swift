import Foundation
import Testing
@testable import PercolatorProtocol

/// #826: `usage.refresh` asks the daemon to re-read one account's usage now (a popover opened); answered `.accepted`,
/// the figures arrive on the `usage` event.
@Suite(.timeLimit(.minutes(1))) struct UsageRefreshWireTests {
    @Test func theRequestIsPinnedByGoldenJSON() throws {
        let envelope = Envelope.request(id: 5, .usageRefresh(AccountTarget(accountID: "default:codex")))
        let json = String(decoding: try PercolatorJSON.encoder().encode(envelope), as: UTF8.self)
        #expect(json == #"{"id":5,"method":"usage.refresh","params":{"accountID":"default:codex"},"type":"req"}"#)
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: Data(json.utf8)) == envelope)
    }

    @Test func modelWeeklyUpdatedAtIsOptionalAndTolerant() throws {
        let date = Date(timeIntervalSince1970: 100)
        let usage = AccountUsage(updatedAt: date, modelWeekly: [], modelWeeklyUpdatedAt: Date(timeIntervalSince1970: 50))
        let json = String(decoding: try PercolatorJSON.encoder().encode(usage), as: UTF8.self)
        #expect(json == #"{"modelWeekly":[],"modelWeeklyUpdatedAt":"1970-01-01T00:00:50.000Z","updatedAt":"1970-01-01T00:01:40.000Z"}"#)
        #expect(try PercolatorJSON.decoder().decode(AccountUsage.self, from: Data(json.utf8)) == usage)
        #expect(usage.modelWeeklyRecordedAt == Date(timeIntervalSince1970: 50))
        let older = try PercolatorJSON.decoder().decode(AccountUsage.self, from: Data(#"{"updatedAt":"1970-01-01T00:01:40.000Z"}"#.utf8))
        #expect(older.modelWeeklyUpdatedAt == nil)
        #expect(older.modelWeeklyRecordedAt == date, "unknown reads as updatedAt")
        let malformed = try PercolatorJSON.decoder().decode(
            AccountUsage.self, from: Data(#"{"updatedAt":"1970-01-01T00:01:40.000Z","modelWeeklyUpdatedAt":7}"#.utf8))
        #expect(malformed.modelWeeklyUpdatedAt == nil)
    }

    @Test func paramsWithoutTheAccountFailToDecode() {
        let json = #"{"id":5,"method":"usage.refresh","params":{},"type":"req"}"#
        #expect(throws: DecodingError.self) { try PercolatorJSON.decoder().decode(Envelope.self, from: Data(json.utf8)) }
    }
}
