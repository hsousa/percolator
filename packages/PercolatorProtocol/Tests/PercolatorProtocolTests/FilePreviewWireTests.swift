import Foundation
import Testing
@testable import PercolatorProtocol

/// Wire shapes added in 86 (#474, ADR 0004): ranged reads, per-file follow, oversized previews, `fileTooLarge`.
@Suite(.timeLimit(.minutes(1))) struct FilePreviewWireTests {
    static let session = SessionID(host: HostID(rawValue: "mac"), local: "s")

    private static func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    private static func roundTrip(_ envelope: Envelope) throws -> Envelope {
        try PercolatorJSON.decoder().decode(Envelope.self, from: PercolatorJSON.encoder().encode(envelope))
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(text.utf8))
    }

    @Test func requestsRoundTripWithTheirMethods() throws {
        let path = FilePathParams(sessionID: Self.session, path: "/tmp/a.png")
        let cases: [(Request, String)] = [
            (.filesReadRange(FileRangeParams(sessionID: Self.session, path: "a.pdf", offset: 4, length: 8)), "files.readRange"),
            (.filesWatch(path), "files.watch"),
            (.filesUnwatch(path), "files.unwatch"),
        ]
        for (request, method) in cases {
            #expect(request.method == method)
            let envelope = Envelope.request(id: 3, request)
            #expect(try Self.roundTrip(envelope) == envelope)
        }
    }

    @Test func rangeParamsGolden() throws {
        let params = FileRangeParams(sessionID: Self.session, path: "a.pdf", offset: 4, length: 8)
        #expect(try Self.json(params) == #"{"length":8,"offset":4,"path":"a.pdf","sessionID":"mac:s"}"#)
    }

    @Test func chunkGoldenAndLimits() throws {
        let chunk = FileChunk(data: Data([1, 2, 3]), total: 9, version: "v1")
        #expect(try Self.json(chunk) == #"{"data":"AQID","total":9,"version":"v1"}"#)
        let envelope = Envelope.response(id: 4, .fileChunk(chunk))
        #expect(try Self.json(envelope) == #"{"id":4,"ok":true,"result":{"kind":"fileChunk","value":{"data":"AQID","total":9,"version":"v1"}},"type":"res"}"#)
        #expect(try Self.roundTrip(envelope) == envelope)
        #expect(FileChunk.maxLength == 4 << 20)
        #expect(FileChunk.maxFileBytes == 64 << 20)
    }

    @Test func oversizedContentGoldenAndOlderKindsStayBinary() throws {
        let content = FileContent.oversized(type: "application/pdf", size: 9_000_000)
        #expect(try Self.json(content) == #"{"kind":"oversized","size":9000000,"type":"application/pdf"}"#)
        #expect(try Self.decode(FileContent.self, try Self.json(content)) == content)
        #expect(content.size == 9_000_000)
        // A kind from a newer peer still reads as binary.
        #expect(try Self.decode(FileContent.self, #"{"kind":"hologram","size":3}"#) == .binary(size: 3))
        // An oversized answer without a type is malformed: binary, never a failed envelope.
        #expect(try Self.decode(FileContent.self, #"{"kind":"oversized","size":3}"#) == .binary(size: 3))
    }

    /// #1572: audio and video carry no bytes; a malformed answer is binary, never a failed envelope.
    @Test func mediaContentGoldenAndMalformedIsBinary() throws {
        let content = FileContent.media(type: "video/mp4", size: 9_000_000_000, version: "v1")
        #expect(try Self.json(content) == #"{"kind":"media","size":9000000000,"type":"video/mp4","version":"v1"}"#)
        #expect(try Self.decode(FileContent.self, try Self.json(content)) == content)
        #expect(content.size == 9_000_000_000)
        #expect(try Self.decode(FileContent.self, #"{"kind":"media","size":3,"version":"v"}"#) == .binary(size: 3))
        #expect(try Self.decode(FileContent.self, #"{"kind":"media","size":3,"type":"video/mp4"}"#) == .binary(size: 3))
        #expect(try Self.decode(FileContent.self, #"{"kind":"media","size":3,"type":1,"version":"v"}"#) == .binary(size: 3))
    }

    @Test func fileChangedEnvelopeGoldenAndTolerantChange() throws {
        let changed = FileChanged(sessionID: Self.session, path: "/tmp/a.png", change: .deleted)
        let envelope = Envelope.fileChanged(changed)
        #expect(try Self.json(envelope) == #"{"payload":{"change":"deleted","path":"/tmp/a.png","sessionID":"mac:s"},"type":"file"}"#)
        #expect(try Self.roundTrip(envelope) == envelope)
        for change in [FileChange.modified, .deleted, .created] {
            #expect(try Self.roundTrip(.fileChanged(FileChanged(sessionID: Self.session, path: "a", change: change))) == .fileChanged(FileChanged(sessionID: Self.session, path: "a", change: change)))
        }
        // An unknown change from a newer peer reads as modified (the client re-reads).
        let unknown = try Self.decode(FileChanged.self, #"{"change":"renamed","path":"a","sessionID":"mac:s"}"#)
        #expect(unknown.change == .modified)
    }

    @Test func fileTooLargeErrorCode() throws {
        let error = ProtocolError(code: .fileTooLarge, message: "x")
        #expect(try Self.json(error).contains(#""code":"fileTooLarge""#))
        #expect(FileWatchLimits.maxPerConnection == 32)
    }
}
