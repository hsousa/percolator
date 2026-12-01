import Foundation
@testable import PercolatorProtocol
import Testing

/// 165 (#1153): `diff.blob` and its answer.
@Suite(.timeLimit(.minutes(1))) struct DiffBlobWireTests {
    static func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(json.utf8))
    }

    static func encoded(_ value: some Encodable) throws -> String {
        let encoder = PercolatorJSON.encoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    static let session = SessionID(host: HostID(rawValue: "studio"), local: "s1")

    @Test func requestIsGolden() throws {
        let request = Envelope.request(id: 3, .diffBlob(DiffBlobParams(sessionID: Self.session, path: "a.png", side: .base)))
        let json = #"{"id":3,"method":"diff.blob","params":{"path":"a.png","sessionID":"studio:s1","side":"base"},"type":"req"}"#
        #expect(try Self.encoded(request) == json)
        #expect(try Self.decode(Envelope.self, json) == request)
    }

    @Test func sizeOnlyIsSentOnlyWhenSet() throws {
        let params = DiffBlobParams(sessionID: Self.session, path: "a", side: .current, sizeOnly: true)
        let json = #"{"path":"a","sessionID":"studio:s1","side":"current","sizeOnly":true}"#
        #expect(try Self.encoded(params) == json)
        #expect(try Self.decode(DiffBlobParams.self, json) == params)
    }

    @Test(arguments: [
        #"{"path":"a","sessionID":"studio:s1","side":"head"}"#, #"{"path":"a","sessionID":"studio:s1"}"#,
        #"{"path":"a","sessionID":"studio:s1","side":"base","sizeOnly":"yes"}"#, #"{"sessionID":"studio:s1","side":"base"}"#,
    ])
    func aMalformedRequestFails(json: String) {
        #expect(throws: (any Error).self) { try Self.decode(DiffBlobParams.self, json) }
    }

    @Test func answerIsGolden() throws {
        let blob = DiffBlob(sessionID: Self.session, path: "a.png", side: .current, size: 3, data: Data([1, 2, 3]))
        let json = #"{"id":3,"ok":true,"result":{"kind":"diffBlob","value":{"data":"AQID","path":"a.png","sessionID":"studio:s1","side":"current","size":3}},"type":"res"}"#
        let envelope = Envelope.response(id: 3, .diffBlob(blob))
        #expect(try Self.encoded(envelope) == json)
        #expect(try Self.decode(Envelope.self, json) == envelope)
    }

    @Test func anAnswerWithoutBytesOmitsData() throws {
        let blob = DiffBlob(sessionID: Self.session, path: "a", side: .base, size: 9_000_000, data: nil)
        #expect(try Self.encoded(blob) == #"{"path":"a","sessionID":"studio:s1","side":"base","size":9000000}"#)
    }

    @Test func malformedDataDecodesAsNoBytes() throws {
        let blob = try Self.decode(DiffBlob.self, #"{"data":7,"path":"a","sessionID":"studio:s1","side":"base","size":4}"#)
        #expect(blob.data == nil)
        #expect(blob.size == 4)
    }

    @Test func aMissingSizeIsTheDataLength() throws {
        let blob = try Self.decode(DiffBlob.self, #"{"data":"AQID","path":"a","sessionID":"studio:s1","side":"base"}"#)
        #expect(blob.size == 3)
    }

    @Test func theByteCapIsTheAttachmentReadCap() {
        #expect(DiffBlob.maxBytes == 8 << 20)
    }
}
