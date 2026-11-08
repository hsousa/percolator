import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct FilesWireTests {
    static let session = SessionID(host: HostID(rawValue: "mac"), local: "s")

    private static func roundTrip(_ envelope: Envelope) throws -> Envelope {
        try PercolatorJSON.decoder().decode(Envelope.self, from: PercolatorJSON.encoder().encode(envelope))
    }

    private static func object(_ value: some Encodable) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])
    }

    @Test func fileEntryKeysAndKindStringsArePinned() throws {
        let file = try Self.object(FileEntry(name: "a", kind: .file, size: 3, ignored: true))
        #expect(Set(file.keys) == ["name", "kind", "size", "ignored"])
        #expect(file["kind"] as? String == "file")
        #expect(file["ignored"] as? Bool == true)
        let dir = try Self.object(FileEntry(name: "d", kind: .dir))
        #expect(Set(dir.keys) == ["name", "kind", "ignored"])
        #expect(dir["kind"] as? String == "dir")
        #expect(dir["ignored"] as? Bool == false)
        let link = try Self.object(FileEntry(name: "l", kind: .symlink))
        #expect(link["kind"] as? String == "symlink")
    }

    @Test func requestsRoundTripWithTheirMethods() throws {
        let target = SessionTarget(sessionID: Self.session)
        let cases: [(Request, String)] = [
            (.filesList(FilePathParams(sessionID: Self.session, path: "")), "files.list"),
            (.filesRead(FilePathParams(sessionID: Self.session, path: "Sources/a.swift")), "files.read"),
            (.filesSearch(FileSearchParams(sessionID: Self.session, query: "main")), "files.search"),
            (.filesSubscribe(target), "files.subscribe"),
            (.filesUnsubscribe(target), "files.unsubscribe"),
        ]
        for (request, method) in cases {
            #expect(request.method == method)
            let envelope = Envelope.request(id: 3, request)
            #expect(try Self.roundTrip(envelope) == envelope)
        }
    }

    @Test func resultsRoundTrip() throws {
        let responses: [Response] = [
            .fileListing(FileListing(entries: [FileEntry(name: "Sources", kind: .dir), FileEntry(name: "a.txt", kind: .file, size: 3, ignored: true), FileEntry(name: "l", kind: .symlink)])),
            .fileListing(FileListing(entries: [FileEntry(name: "a", kind: .file)], truncated: true)),
            .fileContent(.text("hi\n", truncated: false, size: 3)),
            .fileContent(.image(Data([0x89, 0x50]), type: "image/png", size: 2)),
            .fileContent(.binary(size: 9)),
            .fileSearch(FileSearchResult(paths: ["Sources/main.swift"], truncated: true)),
        ]
        for response in responses {
            let envelope = Envelope.response(id: 4, response)
            #expect(try Self.roundTrip(envelope) == envelope)
        }
    }

    @Test func fileListingWireShapeOmitsANilTruncatedAndDecodesWithoutIt() throws {
        let response = Envelope.response(id: 4, .fileListing(FileListing(entries: [FileEntry(name: "d", kind: .dir)])))
        let json = String(decoding: try PercolatorJSON.encoder().encode(response), as: UTF8.self)
        #expect(json.contains(#""kind":"fileListing""#))
        #expect(json.contains(#"{"entries":[{"ignored":false,"kind":"dir","name":"d"}]}"#))
        let truncated = try Self.object(FileListing(entries: [], truncated: true))
        #expect(Set(truncated.keys) == ["entries", "truncated"])
        #expect(truncated["truncated"] as? Bool == true)
        let decoded = try PercolatorJSON.decoder().decode(FileListing.self, from: Data(#"{"entries":[]}"#.utf8))
        #expect(decoded == FileListing(entries: []))
        #expect(decoded.truncated == nil)
    }

    @Test func fileContentCasesHaveTheirWireShape() throws {
        let text = try Self.object(FileContent.text("hi", truncated: true, size: 5_000_000))
        #expect(text["kind"] as? String == "text")
        #expect(text["text"] as? String == "hi")
        #expect(text["truncated"] as? Bool == true)
        #expect(text["size"] as? Int == 5_000_000)
        let image = try Self.object(FileContent.image(Data([1, 2, 3]), type: "image/png", size: 3))
        #expect(image["kind"] as? String == "image")
        #expect(image["data"] as? String == Data([1, 2, 3]).base64EncodedString())
        #expect(image["type"] as? String == "image/png")
        let binary = try Self.object(FileContent.binary(size: 7))
        #expect(Set(binary.keys) == ["kind", "size"])
    }

    @Test func unknownKindsDecodeAsLeavesAndBinary() throws {
        let content = try PercolatorJSON.decoder().decode(FileContent.self, from: Data(#"{"kind":"video","size":12}"#.utf8))
        #expect(content == .binary(size: 12))
        let entry = try PercolatorJSON.decoder().decode(FileEntry.self, from: Data(#"{"name":"x","kind":"socket","ignored":false}"#.utf8))
        #expect(entry.kind == .file)
    }

    @Test func filesChangedIsItsOwnEnvelopeTypeAndOmitsANilOverflow() throws {
        let envelope = Envelope.filesChanged(FilesChanged(sessionID: Self.session, dirs: ["", "Sources"]))
        let json = String(decoding: try PercolatorJSON.encoder().encode(envelope), as: UTF8.self)
        #expect(json == #"{"payload":{"dirs":["","Sources"],"sessionID":"mac:s"},"type":"files"}"#)
        #expect(try Self.roundTrip(envelope) == envelope)
        let overflow = Envelope.filesChanged(FilesChanged(sessionID: Self.session, dirs: [], overflow: true))
        #expect(try Self.roundTrip(overflow) == overflow)
    }

    @Test func outsideWorkspaceCodeDecodes() throws {
        let code = try PercolatorJSON.decoder().decode(ProtocolError.Code.self, from: Data(#""outsideWorkspace""#.utf8))
        #expect(code == .outsideWorkspace)
    }

    @Test func notSubscribedIsItsOwnCodeAndRoundTripsInAFailure() throws {
        let code = try PercolatorJSON.decoder().decode(ProtocolError.Code.self, from: Data(#""notSubscribed""#.utf8))
        #expect(code == .notSubscribed)
        let envelope = Envelope.response(id: 3, .failure(ProtocolError(code: .notSubscribed, message: "Subscribe to session:mac:s first")))
        let json = String(decoding: try PercolatorJSON.encoder().encode(envelope), as: UTF8.self)
        #expect(json.contains(#""code":"notSubscribed""#))
        #expect(try Self.roundTrip(envelope) == envelope)
    }

    @Test func theFilesSurfaceHasItsKindAndSurvivesALayoutRoundTrip() throws {
        let json = String(decoding: try PercolatorJSON.encoder().encode(Surface.files), as: UTF8.self)
        #expect(json == #"{"kind":"files"}"#)
        #expect(Surface.files.id == "files")
        var layout = SessionLayout()
        layout.main = [.files]
        #expect(try PercolatorJSON.decoder().decode(SessionLayout.self, from: PercolatorJSON.encoder().encode(layout)) == layout)
    }

    @Test func missingOptionalFieldsDecodeToDefaults() throws {
        let decoder = PercolatorJSON.decoder()
        let changed = try decoder.decode(FilesChanged.self, from: Data(#"{"sessionID":"mac:s","dirs":["a"]}"#.utf8))
        #expect(changed.overflow == nil)
        #expect(changed.dirs == ["a"])
        let text = try decoder.decode(FileContent.self, from: Data(#"{"kind":"text","text":"x"}"#.utf8))
        #expect(text == .text("x", truncated: false, size: 0))
        let binary = try decoder.decode(FileContent.self, from: Data(#"{"kind":"binary"}"#.utf8))
        #expect(binary == .binary(size: 0))
        let entry = try decoder.decode(FileEntry.self, from: Data(#"{"name":"d","kind":"dir","ignored":false}"#.utf8))
        #expect(entry.size == nil)
    }

    @Test func fileContentSizeIsTheSameForEveryCase() {
        #expect(FileContent.text("a", truncated: true, size: 9).size == 9)
        #expect(FileContent.image(Data(), type: "image/png", size: 8).size == 8)
        #expect(FileContent.binary(size: 7).size == 7)
        #expect(FileContent.maxTextBytes == 1_048_576)
        #expect(FileContent.maxImageBytes == 8_388_608)
        #expect(FileSearchResult.maxPaths == 500)
        #expect(FileListing.maxEntries == 20_000)
    }

    @Test func malformedFileContentThrows() {
        let decoder = PercolatorJSON.decoder()
        #expect(throws: (any Error).self) { try decoder.decode(FileContent.self, from: Data(#"{"size":1}"#.utf8)) }
        #expect(throws: (any Error).self) { try decoder.decode(FileContent.self, from: Data(#"{"kind":"text"}"#.utf8)) }
        #expect(throws: (any Error).self) { try decoder.decode(FileContent.self, from: Data(#"{"kind":"image","type":"image/png"}"#.utf8)) }
    }

    @Test func filesSurfaceDecodesAsKnownAndAnUnknownKindStillRoundTrips() throws {
        let decoder = PercolatorJSON.decoder()
        #expect(try decoder.decode(Surface.self, from: Data(#"{"kind":"files"}"#.utf8)) == .files)
        let unknown = try decoder.decode(Surface.self, from: Data(#"{"kind":"browser","url":"x"}"#.utf8))
        guard case .unknown(let kind, _, _) = unknown else {
            Issue.record("expected unknown")
            return
        }
        #expect(kind == "browser")
        #expect(try decoder.decode(Surface.self, from: PercolatorJSON.encoder().encode(unknown)) == unknown)
    }
}
