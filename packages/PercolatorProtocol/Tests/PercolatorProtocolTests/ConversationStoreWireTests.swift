import Foundation
@testable import PercolatorProtocol
import Testing

/// 143 (#868): `ToolResult.omittedBytes` and `DiskUsage`'s database sizes, both optional and tolerant.
@Suite(.timeLimit(.minutes(1))) struct ConversationStoreWireTests {
    static func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(json.utf8))
    }

    static func encoded(_ value: some Encodable) throws -> String {
        let encoder = PercolatorJSON.encoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    @Test func omittedBytesRoundTripsAndIsOmittedWhenNil() throws {
        let cut = ToolResult(toolUseID: "t", content: "a", isError: false, truncated: true, omittedBytes: 12)
        #expect(try Self.encoded(cut) == #"{"content":"a","isError":false,"omittedBytes":12,"toolUseID":"t","truncated":true}"#)
        #expect(try Self.decode(ToolResult.self, Self.encoded(cut)) == cut)
        let whole = ToolResult(toolUseID: "t", content: "a", isError: false, truncated: false)
        #expect(try Self.encoded(whole) == #"{"content":"a","isError":false,"toolUseID":"t","truncated":false}"#)
    }

    @Test(arguments: [#""x""#, "0", "-3", "1.5", "null"]) func aBadOmittedBytesDecodesNil(value: String) throws {
        let result = try Self.decode(ToolResult.self, #"{"toolUseID":"t","content":"","isError":false,"truncated":true,"omittedBytes":\#(value)}"#)
        #expect(result.omittedBytes == nil)
        #expect(result.truncated)
    }

    @Test func databaseSizesRoundTripAndToleratesBadValues() throws {
        let base = #"{"projectID":"h:p","scannedAt":"1970-01-01T00:00:00.000Z","volumes":[],"checkouts":[]"#
        let usage = try Self.decode(DiskUsage.self, base + #","databaseBytes":10,"databaseBackupBytes":30}"#)
        #expect(usage.databaseBytes == 10 && usage.databaseBackupBytes == 30)
        let bad = try Self.decode(DiskUsage.self, base + #","databaseBytes":"x","databaseBackupBytes":-1}"#)
        #expect(bad.databaseBytes == nil && bad.databaseBackupBytes == nil)
        let older = try Self.decode(DiskUsage.self, base + "}")
        #expect(older.databaseBytes == nil)
        #expect(!(try Self.encoded(older)).contains("database"))
    }
}
